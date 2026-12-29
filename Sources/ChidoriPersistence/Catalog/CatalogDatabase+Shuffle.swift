import GRDB
import ChidoriDomain
import ChidoriServices

/// Reading populations for ordering sessions.
extension CatalogDatabase: ShuffleCatalog {
    public func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        let read: ShuffleItems = switch population {
        case .folder(let id, let includesSubfolders):
            // A check between two items is enough, because the first one comes at once.
            try readForShuffle { db in
                try Self.requireFolder(db, id)
                return try Self.shuffleItems(
                    db, sql: Self.populationSQL(groupedBy: configuration.grouping),
                    arguments: [id, includesSubfolders], inFolder: id, includesSubfolders: includesSubfolders,
                    for: configuration, checkCancellation: checkCancellation)
            }
        case .collection(let id):
            // SQLite can look for a second before it finds an item. The asynchronous `read`
            // interrupts it when the task is canceled.
            try await readInterruptibly { db in
                let query = try Self.query(db, forSmartCollection: id)
                let group = Self.groupSQL(of: configuration.grouping)
                // By ID, so the items of a folder mostly come one after another here too.
                let (sql, arguments) = query.statement(
                    selecting: ["items.id", "items.is_missing OR folders.is_missing", group?.sql]
                        .compactMap { $0 }.joined(separator: ", "),
                    columns: Set(["is_missing", "folder_id", group?.column].compactMap { $0 }),
                    joining: Self.itemFolderJoin)
                return try Self.shuffleItems(
                    db, sql: sql, arguments: arguments, inFolder: Self.rootFolderID(db),
                    includesSubfolders: true, for: configuration, checkCancellation: checkCancellation)
            }
        }
        // Sorting comes after the read: a long read would keep SQLite from tidying up its
        // write-ahead log.
        let input = if let grouping = configuration.grouping {
            try ShuffleInput(
                read.items, groupedBy: grouping, in: read.tree, missingItemIDs: read.missingItemIDs,
                checkCancellation: checkCancellation)
        } else {
            try ShuffleInput(
                ungrouped: read.itemIDs, missingItemIDs: read.missingItemIDs,
                checkCancellation: checkCancellation)
        }
        return PopulationInput(input: input, lastItemID: read.lastItemID)
    }

    /// A population as it was read, not sorted yet.
    private struct ShuffleItems: Sendable {
        /// Only without groups.
        var itemIDs: [Int64] = []
        /// Only with groups.
        var items: [ShuffleItem] = []
        var missingItemIDs: [Int64] = []
        /// Only if the configuration needs it.
        var tree: ShuffleFolderTree?
        var lastItemID: Int64 = 0
    }

    /// Reads items, whether each is missing, and what decides its group. All of it in one
    /// `read`, which sees the catalog at one moment.
    ///
    /// - Parameters:
    ///   - sql: Returns these three columns, or two without groups.
    ///   - folderID: The folder that the tree begins at.
    private static func shuffleItems(
        _ db: Database, sql: String, arguments: StatementArguments,
        inFolder folderID: Int64, includesSubfolders: Bool, for configuration: ShuffleConfiguration,
        checkCancellation: () throws -> Void
    ) throws -> ShuffleItems {
        let grouping = configuration.grouping
        var read = ShuffleItems()
        if configuration.needsFolderTree || grouping == .topLevelFolder {
            read.tree = try folderTree(db, inFolder: folderID, includesSubfolders: includesSubfolders)
        }
        // Has to stay in the same `read` as the items. If photos were indexed
        // between two reads, their IDs could be below this one without being
        // among the items, and refreshes would skip them until indexing ends.
        read.lastItemID = try lastItemID(db)

        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        var topLevel: (folderID: Int64, group: ShuffleGroupKey)?
        var count = 0
        // GRDB uses the same `Row` for every step, and `row[0]` reads the
        // number directly from SQLite. So no object is made for an item.
        while let row = try rows.next() {
            if count.isMultiple(of: itemsPerCancellationCheck) { try checkCancellation() }
            count += 1
            let id: Int64 = row[0]
            // Nothing checks this again: an ordering session relies on it.
            guard id > 0 else { throw CatalogError.invalidStoredData }
            if row[1] as Bool {
                read.missingItemIDs.append(id)
                continue
            }
            let group: ShuffleGroupKey
            switch grouping {
            case nil:
                read.itemIDs.append(id)
                continue
            case .folder:
                group = .folder(row[2])
            case .topLevelFolder:
                // The items of a folder come one after another, so this looks
                // up each folder only once.
                let folderID: Int64 = row[2]
                if let topLevel, topLevel.folderID == folderID {
                    group = topLevel.group
                } else {
                    guard let branch = read.tree?.topLevelFolder(of: folderID) else {
                        throw ShuffleError.itemInUnknownFolder(itemID: id, folderID: folderID)
                    }
                    group = .folder(branch)
                    topLevel = (folderID, group)
                }
            case .captureYear:
                group = .captureYear(row[2])
            case .captureMonth:
                group = .captureMonth(row[2])
            case .captureDay:
                group = .captureDay(row[2])
            case .colorLabel:
                group = .colorLabel(try (row[2] as Int?).map { try value(at: $0) })
            case .kind:
                group = .kind(try value(at: row[2]))
            }
            read.items.append(ShuffleItem(id: id, group: group))
        }
        return read
    }

    public func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        switch population {
        case .folder(let id, let includesSubfolders):
            // As in `shuffleInput`: the first item comes at once.
            try readForShuffle { db in
                try Self.requireFolder(db, id)
                return try Self.itemIDs(
                    db, sql: itemID == nil ? Self.allItemIDsSQL : Self.newerItemIDsSQL,
                    arguments: [id, includesSubfolders] + StatementArguments(itemID.map { [$0] } ?? []),
                    checkCancellation: checkCancellation)
            }
        case .collection(let id):
            try await readInterruptibly { db in
                let query = try Self.query(db, forSmartCollection: id).statement(
                    selecting: "items.id", newerThan: itemID)
                return try Self.itemIDs(
                    db, sql: query.sql, arguments: query.arguments, checkCancellation: checkCancellation)
            }
        }
    }

    private static func itemIDs(
        _ db: Database, sql: String, arguments: StatementArguments, checkCancellation: () throws -> Void
    ) throws -> PopulationItemIDs {
        let ids = try Int64.fetchCursor(db, sql: sql, arguments: arguments)
        var itemIDs: [Int64] = []
        while let id = try ids.next() {
            if itemIDs.count.isMultiple(of: itemsPerCancellationCheck) { try checkCancellation() }
            guard id > 0 else { throw CatalogError.invalidStoredData }
            itemIDs.append(id)
        }
        // In the same `read` as the items, as in `shuffleItems`.
        return PopulationItemIDs(itemIDs: itemIDs, lastItemID: try lastItemID(db))
    }

    public func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        // The asynchronous `read` interrupts SQLite when the task is canceled,
        // also while it still sorts and hasn't returned a row.
        try await readInterruptibly { db in
            let query: (sql: String, arguments: StatementArguments)
            switch population {
            case .folder(let id, let includesSubfolders):
                try Self.requireFolder(db, id)
                query = Self.sortedItemIDs(inFolder: id, includesSubfolders: includesSubfolders, by: order)
            case .collection(let id):
                query = try Self.query(db, forSmartCollection: id).statement(
                    selecting: "items.id",
                    columns: Set(["canonical_name", "folder_id", Self.dateColumn(of: order)].compactMap { $0 }),
                    joining: Self.itemPlaceJoin, orderedBy: Self.orderAcrossFoldersSQL(order))
            }
            let ids = try Int64.fetchCursor(db, sql: query.sql, arguments: query.arguments)
            var itemIDs: [Int64] = []
            while let id = try ids.next() {
                guard id > 0 else { throw CatalogError.invalidStoredData }
                itemIDs.append(id)
            }
            // In the same `read` as the items, as in `shuffleInput`.
            return PopulationItemIDs(itemIDs: itemIDs, lastItemID: try Self.lastItemID(db))
        }
    }

    // MARK: Queries

    /// The open folder and, if `?2` is true, everything below it.
    ///
    /// `UNION` instead of `UNION ALL` leaves out folders that are already there.
    /// Otherwise folders that contain each other would keep this going forever.
    static let insideSQL = """
        WITH RECURSIVE inside(folder_id, is_missing) AS (
            SELECT id, is_missing FROM folders WHERE id = ?1
            UNION
            SELECT folders.id, folders.is_missing
            FROM inside CROSS JOIN folders ON folders.parent_id = inside.folder_id
            WHERE ?2
        )
        """

    /// Reads each item's ID, whether it is missing, and what decides its group.
    ///
    /// `CROSS JOIN` makes SQLite go through the folders and find the items of each
    /// in the index, instead of going through all items of the library.
    static func populationSQL(groupedBy grouping: ShuffleGrouping?) -> String {
        let columns = ["items.id", "items.is_missing OR inside.is_missing", groupSQL(of: grouping)?.sql]
        return """
            \(insideSQL)
            SELECT \(columns.compactMap { $0 }.joined(separator: ", "))
            FROM inside CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
            """
    }

    /// What decides the group of an item, and the column that it reads.
    private static func groupSQL(of grouping: ShuffleGrouping?) -> (sql: String, column: String)? {
        switch grouping {
        case nil: nil
        case .folder, .topLevelFolder: ("items.folder_id", "folder_id")
        case .captureYear, .captureMonth, .captureDay: ("items.capture_date", "capture_date")
        case .colorLabel: (positionSQL(of: "items.color_label", in: Label.self), "color_label")
        case .kind: (positionSQL(of: "items.kind", in: MediaKind.self), "kind")
        }
    }

    /// The folder of each item that a smart collection finds.
    private static let itemFolderJoin = "CROSS JOIN folders ON folders.id = items.folder_id"

    /// The place of each item's folder, for `orderAcrossFoldersSQL`.
    ///
    /// Nobody knows yet in which folders the items are, so this numbers all of them. The order
    /// also begins with the volume because an index has the paths like that, which saves
    /// sorting them. It changes nothing: all folders are on the volume of the root folder.
    private static let itemPlaceJoin = """
        CROSS JOIN (
            SELECT folders.id AS folder_id,
                row_number() OVER (ORDER BY folders.volume_id, folders.canonical_key) AS place
            FROM folders
        ) AS places ON places.folder_id = items.folder_id
        """

    static let allItemIDsSQL = """
        \(insideSQL)
        SELECT items.id
        FROM inside CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
        """

    /// Finds the item IDs of a population in the order of `FolderSort`.
    ///
    /// The index of a single folder already has its items in that order. Across
    /// folders, SQLite reads the same index of each folder and sorts all items. An
    /// index for that would be large, and slower for all but the largest folders
    /// (decision 0022).
    static func sortedItemIDs(
        inFolder folderID: Int64, includesSubfolders: Bool, by order: StoredSortOrder
    ) -> (sql: String, arguments: StatementArguments) {
        guard includesSubfolders else {
            return (mediaItemIDsSQL(sortedBy: order), [folderID])
        }
        let sql = """
            \(insideSQL)
            SELECT items.id
            FROM (
                SELECT folders.id AS folder_id, row_number() OVER (ORDER BY folders.canonical_key) AS place
                FROM inside CROSS JOIN folders ON folders.id = inside.folder_id
            ) AS places
            CROSS JOIN media_items AS items ON items.folder_id = places.folder_id
            ORDER BY \(orderAcrossFoldersSQL(order))
            """
        return (sql, [folderID, true])
    }

    /// `FolderSort`, also for a smart collection.
    ///
    /// `places` has a number for each folder: its place when all are sorted by their paths, which
    /// no two share. Comparing the numbers gives the same order as comparing the paths. But
    /// SQLite writes what it sorts by into temporary files, once for each photo, and with long
    /// folder names the paths were more than nine tenths of that (#1127).
    private static func orderAcrossFoldersSQL(_ order: StoredSortOrder) -> String {
        // SQLite puts NULL below every number, so last if the highest is first.
        let date = dateColumn(of: order).map { "items.\($0) DESC, " } ?? ""
        return "\(date)items.canonical_name, places.place, items.id"
    }

    /// The column that an order compares before the names.
    private static func dateColumn(of order: StoredSortOrder) -> String? {
        switch order {
        case .filename: nil
        case .captureDate: "capture_date"
        case .dateModified: "modified_at"
        case .dateAdded: "date_added"
        }
    }

    /// Only looks at the items above the ID `?3`. The `+` keeps SQLite from using
    /// an index on the folder, because it would then go through every item of all
    /// these folders to find the few new ones.
    static let newerItemIDsSQL = """
        \(insideSQL)
        SELECT id FROM media_items
        WHERE id > ?3 AND +folder_id IN (SELECT folder_id FROM inside)
        """

    static let folderLinksSQL = """
        \(insideSQL)
        SELECT folders.id, folders.parent_id
        FROM inside CROSS JOIN folders ON folders.id = inside.folder_id
        """

    /// SQL for the position of a stored name among the cases of its type. Numbers
    /// are read much faster than millions of small strings. A name that isn't
    /// known gives -1.
    private static func positionSQL<Value: CaseIterable & RawRepresentable>(
        of column: String, in type: Value.Type
    ) -> String where Value.RawValue == String {
        let cases = type.allCases.enumerated().map { "WHEN '\($1.rawValue)' THEN \($0)" }
        return """
            CASE WHEN \(column) IS NOT NULL
            THEN CASE \(column) \(cases.joined(separator: " ")) ELSE -1 END END
            """
    }

    /// The reverse of `positionSQL`.
    private static func value<Value: CaseIterable>(at position: Int) throws -> Value
    where Value.AllCases == [Value] {
        guard Value.allCases.indices.contains(position) else {
            throw CatalogError.invalidStoredData
        }
        return Value.allCases[position]
    }

    // MARK: Helpers

    /// As often as the shuffle itself checks.
    private static let itemsPerCancellationCheck = 4_096

    /// Runs one read. Only errors of SQLite become a `storageFailure`; those of
    /// the shuffle and of a cancellation check are passed on.
    private func readForShuffle<Value>(_ body: (Database) throws -> Value) throws -> Value {
        do {
            return try dbQueue.read(body)
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// The same, but SQLite stops when the task is canceled.
    private func readInterruptibly<Value: Sendable>(
        _ body: @escaping @Sendable (Database) throws -> Value
    ) async throws -> Value {
        do {
            return try await dbQueue.read(body)
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// The folder whose items a population has, or the root folder with all others for a
    /// smart collection. Throws `CatalogError.folderNotFound` if it is gone.
    static func folders(
        _ db: Database, of population: Population
    ) throws -> (id: Int64, includesSubfolders: Bool) {
        switch population {
        case .folder(let id, let includesSubfolders):
            try requireFolder(db, id)
            return (id, includesSubfolders)
        case .collection:
            return (try rootFolderID(db), true)
        }
    }

    private static func rootFolderID(_ db: Database) throws -> Int64 {
        guard let id = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE parent_id IS NULL") else {
            throw CatalogError.rootFolderNotFound
        }
        return id
    }

    static func requireFolder(_ db: Database, _ id: Int64) throws {
        guard try Row.fetchOne(
            db, sql: "SELECT 1 FROM folders WHERE id = ?", arguments: [id]) != nil
        else {
            throw CatalogError.folderNotFound(id)
        }
    }

    private static func lastItemID(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM media_items") ?? 0
    }

    private static func folderTree(
        _ db: Database, inFolder folderID: Int64, includesSubfolders: Bool
    ) throws -> ShuffleFolderTree {
        var parents: [(folderID: Int64, parentID: Int64?)] = []
        let rows = try Row.fetchCursor(
            db, sql: folderLinksSQL,
            arguments: [folderID, includesSubfolders])
        while let row = try rows.next() {
            parents.append((row[0], row[1]))
        }
        // The parent of the open folder is outside the tree. If it isn't, the
        // folder is inside itself, and `ShuffleFolderTree` refuses the cycle. No
        // other cycle can be reached from here, because a folder has one parent.
        let rootParentID = parents.first { $0.folderID == folderID }?.parentID
        let isInsideItself = includesSubfolders
            && parents.contains { $0.folderID == rootParentID }
        return try ShuffleFolderTree(parents.map { id, parentID in
            let isRoot = id == folderID && !isInsideItself
            return .init(folderID: id, parentID: isRoot ? nil : parentID)
        })
    }
}
