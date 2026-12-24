import GRDB
import ChidoriDomain
import ChidoriServices

/// Reading populations for ordering sessions, and the seeds of reshuffled folders.
extension CatalogDatabase: ShuffleCatalog {
    public func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationInput {
        let grouping = configuration.grouping
        var itemIDs: [Int64] = []
        var items: [ShuffleItem] = []
        var missingItemIDs: [Int64] = []
        var tree: ShuffleFolderTree?
        var lastItemID: Int64 = 0

        // One `read` sees the catalog at one moment. Sorting comes after it: a
        // long read would keep SQLite from tidying up its write-ahead log.
        try readForShuffle { db in
            try Self.requireFolder(db, population.folderID)
            if configuration.needsFolderTree || grouping == .topLevelFolder {
                tree = try Self.folderTree(db, of: population)
            }
            // Has to stay in the same `read` as the items. If photos were indexed
            // between two reads, their IDs could be below this one without being
            // among the items, and refreshes would skip them until indexing ends.
            lastItemID = try Self.lastItemID(db)

            let rows = try Row.fetchCursor(
                db, sql: Self.populationSQL(groupedBy: grouping),
                arguments: [population.folderID, population.includesSubfolders])
            var topLevel: (folderID: Int64, group: ShuffleGroupKey)?
            var count = 0
            // GRDB uses the same `Row` for every step, and `row[0]` reads the
            // number directly from SQLite. So no object is made for an item.
            while let row = try rows.next() {
                if count.isMultiple(of: Self.itemsPerCancellationCheck) { try checkCancellation() }
                count += 1
                let id: Int64 = row[0]
                // Nothing checks this again: an ordering session relies on it.
                guard id > 0 else { throw CatalogError.invalidStoredData }
                if row[1] as Bool {
                    missingItemIDs.append(id)
                    continue
                }
                let group: ShuffleGroupKey
                switch grouping {
                case nil:
                    itemIDs.append(id)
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
                        guard let branch = tree?.topLevelFolder(of: folderID) else {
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
                    group = .colorLabel(try (row[2] as Int?).map { try Self.value(at: $0) })
                case .kind:
                    group = .kind(try Self.value(at: row[2]))
                }
                items.append(ShuffleItem(id: id, group: group))
            }
        }

        let input = if let grouping {
            try ShuffleInput(
                items, groupedBy: grouping, in: tree, missingItemIDs: missingItemIDs,
                checkCancellation: checkCancellation)
        } else {
            try ShuffleInput(
                ungrouped: itemIDs, missingItemIDs: missingItemIDs,
                checkCancellation: checkCancellation)
        }
        return PopulationInput(input: input, lastItemID: lastItemID)
    }

    public func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationItemIDs {
        try readForShuffle { db in
            try Self.requireFolder(db, population.folderID)
            var arguments: StatementArguments = [population.folderID, population.includesSubfolders]
            if let itemID { arguments += [itemID] }
            let ids = try Int64.fetchCursor(
                db, sql: itemID == nil ? Self.allItemIDsSQL : Self.newerItemIDsSQL,
                arguments: arguments)
            var itemIDs: [Int64] = []
            while let id = try ids.next() {
                if itemIDs.count.isMultiple(of: Self.itemsPerCancellationCheck) {
                    try checkCancellation()
                }
                guard id > 0 else { throw CatalogError.invalidStoredData }
                itemIDs.append(id)
            }
            // In the same `read` as the items, as in `shuffleInput`.
            return PopulationItemIDs(itemIDs: itemIDs, lastItemID: try Self.lastItemID(db))
        }
    }

    public func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        do {
            // The asynchronous `read` interrupts SQLite when the task is canceled,
            // also while it still sorts and hasn't returned a row.
            return try await dbQueue.read { db in
                try Self.requireFolder(db, population.folderID)
                let query = Self.sortedItemIDs(of: population, by: order)
                let ids = try Int64.fetchCursor(db, sql: query.sql, arguments: query.arguments)
                var itemIDs: [Int64] = []
                while let id = try ids.next() {
                    guard id > 0 else { throw CatalogError.invalidStoredData }
                    itemIDs.append(id)
                }
                // In the same `read` as the items, as in `shuffleInput`.
                return PopulationItemIDs(itemIDs: itemIDs, lastItemID: try Self.lastItemID(db))
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    public func shuffleSeed(ofFolder folderID: Int64) throws -> ShuffleSeed? {
        try readForShuffle { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT shuffle_seed FROM folders WHERE id = ?", arguments: [folderID]
            ) else {
                throw CatalogError.folderNotFound(folderID)
            }
            return (row[0] as Int64?).map { ShuffleSeed(rawValue: UInt64(bitPattern: $0)) }
        }
    }

    public func setShuffleSeed(_ seed: ShuffleSeed, ofFolder folderID: Int64) throws {
        do {
            try dbQueue.write { db in
                // SQLite's integers are signed. `bitPattern` keeps the 64 bits, so
                // a large seed is stored as a negative number.
                try db.execute(
                    sql: "UPDATE folders SET shuffle_seed = ? WHERE id = ?",
                    arguments: [Int64(bitPattern: seed.rawValue), folderID])
                guard db.changesCount == 1 else {
                    throw CatalogError.folderNotFound(folderID)
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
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
        let group: String? = switch grouping {
        case nil: nil
        case .folder, .topLevelFolder: "items.folder_id"
        case .captureYear, .captureMonth, .captureDay: "items.capture_date"
        case .colorLabel: positionSQL(of: "items.color_label", in: Label.self)
        case .kind: positionSQL(of: "items.kind", in: MediaKind.self)
        }
        let columns = ["items.id", "items.is_missing OR inside.is_missing", group]
        return """
            \(insideSQL)
            SELECT \(columns.compactMap { $0 }.joined(separator: ", "))
            FROM inside CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
            """
    }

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
        of population: Population, by order: StoredSortOrder
    ) -> (sql: String, arguments: StatementArguments) {
        guard population.includesSubfolders else {
            return (mediaItemIDsSQL(sortedBy: order), [population.folderID])
        }
        // SQLite puts NULL below every number, so last if the highest is first.
        let date = switch order {
        case .filename: ""
        case .captureDate: "items.capture_date DESC, "
        case .dateAdded: "items.date_added DESC, "
        }
        let sql = """
            \(insideSQL)
            SELECT items.id
            FROM inside
            CROSS JOIN folders ON folders.id = inside.folder_id
            CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
            ORDER BY \(date)items.canonical_name, folders.canonical_key, items.id
            """
        return (sql, [population.folderID, true])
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
        _ db: Database, of population: Population
    ) throws -> ShuffleFolderTree {
        var parents: [(folderID: Int64, parentID: Int64?)] = []
        let rows = try Row.fetchCursor(
            db, sql: folderLinksSQL,
            arguments: [population.folderID, population.includesSubfolders])
        while let row = try rows.next() {
            parents.append((row[0], row[1]))
        }
        // The parent of the open folder is outside the tree. If it isn't, the
        // folder is inside itself, and `ShuffleFolderTree` refuses the cycle. No
        // other cycle can be reached from here, because a folder has one parent.
        let rootParentID = parents.first { $0.folderID == population.folderID }?.parentID
        let isInsideItself = population.includesSubfolders
            && parents.contains { $0.folderID == rootParentID }
        return try ShuffleFolderTree(parents.map { folderID, parentID in
            let isRoot = folderID == population.folderID && !isInsideItself
            return .init(folderID: folderID, parentID: isRoot ? nil : parentID)
        })
    }
}
