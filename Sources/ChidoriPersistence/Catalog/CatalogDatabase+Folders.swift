import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder, root-folder and folder-state persistence for `CatalogDatabase`.
extension CatalogDatabase {
    /// Reads the catalog's single root folder, if one has been added.
    public func rootFolder() throws -> RootFolder? {
        try readCatalog { db in
            try Self.fetchRoot(db).map {
                RootFolder(id: $0.id, volumeID: $0.volumeID, path: $0.path, indexState: $0.indexState)
            }
        }
    }

    private static func fetchRoot(_ db: Database) throws -> Folder? {
        try Row.fetchOne(
            db,
            sql: "SELECT \(folderColumns) FROM folders WHERE parent_id IS NULL LIMIT 1"
        ).map { try decodeFolder($0) }
    }

    /// `Folder.isLeftToChoose` in SQL, which stops at the first such folder.
    private static let hasFoldersToChooseSQL = """
        SELECT EXISTS (
            SELECT 1 FROM folders
            WHERE parent_id IS NOT NULL AND is_missing = 0 AND failure IS NULL
                AND last_checked_at IS NULL AND index_state <> 'indexing'
        )
        """

    /// Reads everything in one transaction, so what indexing writes meanwhile is
    /// either in all of it or in none.
    public func indexCoverage() throws -> IndexCoverage? {
        try readCatalog { db in
            guard let root = try Self.fetchRoot(db) else {
                return nil
            }
            return try IndexCoverage(
                root: root,
                folderCounts: Self.countFolders(db, where: Self.isPresent),
                activeJob: Self.fetchActiveIndexJob(db),
                failedFolders: Self.fetchFailedFolders(db),
                nameConflicts: Self.fetchNameConflicts(db),
                hasMissingFolders: Self.hasMissingFolders(db),
                chosenFolderCounts: Self.countFolders(db, where: Self.isChosenAndPresent),
                hasFoldersToChoose: Bool.fetchOne(db, sql: Self.hasFoldersToChooseSQL) ?? false
            )
        }
    }

    /// Reads every known folder, including the root, ordered by catalog ID.
    public func folders() throws -> [Folder] {
        try readCatalog { db in
            try Self.fetchFolders(db)
        }
    }

    /// Reads the folders that couldn't be read, in path order.
    public func failedFolders() throws -> [Folder] {
        try readCatalog { try Self.fetchFailedFolders($0) }
    }

    private static func fetchFailedFolders(_ db: Database) throws -> [Folder] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT \(folderColumns)
                FROM folders
                WHERE failure IS NOT NULL AND is_missing = 0
                ORDER BY canonical_key
                """
        ).map { try decodeFolder($0) }
    }

    /// Groups the index states of all folders that aren't missing into counts
    /// without loading rows.
    public func folderIndexStateCounts() throws -> [IndexState: Int] {
        try countFolders(where: Self.isPresent)
    }

    public func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        try countFolders(where: Self.isChosenAndPresent)
    }

    private static let isPresent = "is_missing = 0"
    /// Repeats the condition of `idx_folders_chosen`, so SQLite reads only that
    /// index.
    static let isChosenAndPresent = "is_chosen = 1 AND is_missing = 0"

    private func countFolders(where condition: String) throws -> [IndexState: Int] {
        try readCatalog { try Self.countFolders($0, where: condition) }
    }

    /// Reads only the index if `condition` is that of `idx_folders_chosen`. It becomes part of the
    /// SQL, so it must be fixed text.
    static func countFoldersSQL(where condition: String) -> String {
        // `COUNT` of a column leaves out the rows where that is NULL.
        """
        SELECT index_state, COUNT(*) AS folder_count, COUNT(last_checked_at) AS checked_count
        FROM folders
        WHERE \(condition)
        GROUP BY index_state
        """
    }

    private static func countFolders(
        _ db: Database, where condition: String
    ) throws -> [IndexState: Int] {
        var counts: [IndexState: Int] = [:]
        for row in try Row.fetchAll(db, sql: countFoldersSQL(where: condition)) {
            guard let state = IndexState(rawValue: row["index_state"]) else {
                throw CatalogError.invalidStoredData
            }
            let count: Int = row["folder_count"]
            let checkedCount: Int = row["checked_count"]
            // `decodeFolder` reads those that were never checked as stale.
            let uncheckedCount = state == .indexed ? count - checkedCount : 0
            for (state, count) in [(state, count - uncheckedCount), (.stale, uncheckedCount)] where count > 0 {
                counts[state, default: 0] += count
            }
        }
        return counts
    }

    /// Reads the folders and files that also exist in another spelling, in path
    /// order.
    public func nameConflicts() throws -> [NameConflict] {
        try readCatalog { try Self.fetchNameConflicts($0) }
    }

    private static func fetchNameConflicts(_ db: Database) throws -> [NameConflict] {
        try Row.fetchAll(db, sql: nameConflictsSQL).compactMap { row in
            guard let path = try? RelativePath(row["display_path"]) else {
                throw CatalogError.invalidStoredData
            }
            let otherName: String = row["other_name"]
            // `Folder` and `MediaItem` leave those out too.
            guard path.isAnotherSpelling(otherName) else { return nil }
            return NameConflict(kind: row["is_folder"] ? .folder : .file, path: path, otherName: otherName)
        }
    }

    /// `CROSS JOIN` makes SQLite start with the few items that have a second
    /// name and look up their folders, instead of going through all folders.
    static let nameConflictsSQL = """
        SELECT display_path, other_name, canonical_key, 1 AS is_folder
        FROM folders WHERE other_name IS NOT NULL AND is_missing = 0
        UNION ALL
        SELECT folders.display_path || '/' || media_items.display_name,
               media_items.other_name,
               folders.canonical_key || '/' || media_items.canonical_name,
               0
        FROM media_items CROSS JOIN folders ON folders.id = media_items.folder_id
        WHERE media_items.other_name IS NOT NULL AND media_items.is_missing = 0
        ORDER BY canonical_key, is_folder DESC
        """

    /// The columns `decodeFolder` needs, for the `SELECT` of every folder query.
    static let folderColumns = """
        id, volume_id, parent_id, display_name, display_path, canonical_key,
        index_state, color_label, last_checked_at, listed_modified_at, failure, is_missing, other_name,
        is_chosen, subfolders_known
        """

    /// Reads all folder rows inside an existing transaction.
    static func fetchFolders(_ db: Database) throws -> [Folder] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(Self.folderColumns)
                FROM folders ORDER BY id
                """
        )
        // A folder is saved after the one it is in, so the path of that one is known already. If
        // it ever isn't, `decodeFolder` only takes longer.
        var paths: [Int64: RelativePath] = [:]
        paths.reserveCapacity(rows.count)
        return try rows.map { row in
            let parentID: Int64? = row["parent_id"]
            let folder = try decodeFolder(row, parentPath: parentID.flatMap { paths[$0] })
            paths[folder.id] = folder.path
            return folder
        }
    }

    /// Persists a folder's already-validated index state, last check, failure and
    /// whether it is missing or chosen, or its subfolders are known, inside a
    /// transaction. They change
    /// together, because `CHECK`s allow a failure or a missing folder only with
    /// some states.
    static func saveFolderIndexState(_ db: Database, _ folder: Folder) throws {
        // An index job saves thousands of them, and SQLite reads the SQL only once.
        try db.cachedStatement(sql: """
            UPDATE folders
            SET index_state = ?, last_checked_at = ?, listed_modified_at = ?, failure = ?, is_missing = ?,
                is_chosen = ?, subfolders_known = ?
            WHERE id = ?
            """).execute(
            arguments: [
                folder.indexState.rawValue,
                folder.lastCheckedAt,
                folder.listedModifiedAt,
                folder.failure?.rawValue,
                folder.isMissing,
                folder.isChosen,
                folder.subfoldersKnown,
                folder.id,
            ]
        )
    }

    /// Saves a folder's names inside a transaction. If its path is spelled
    /// differently now, the folders below it get the new spelling too. Items
    /// store only their names, so they don't change.
    static func saveFolderNames(_ db: Database, _ folder: Folder, isRespelled: Bool) throws {
        try db.execute(
            sql: "UPDATE folders SET display_name = ?, display_path = ?, other_name = ? WHERE id = ?",
            arguments: [folder.displayName, folder.path.displayPath, folder.otherName, folder.id]
        )
        if isRespelled {
            for row in try Row.fetchAll(db, sql: pathsBelowSQL, arguments: [folder.id]) {
                let id: Int64 = row["folder_id"]
                let path: String = row["path"]
                try db.execute(
                    sql: "UPDATE folders SET display_path = ? WHERE id = ?",
                    arguments: [path, id]
                )
            }
        }
    }

    /// Builds the paths of a folder and all folders below it, from its own path
    /// and their names.
    ///
    /// It finds them by their parent instead of by the start of the path, which
    /// could also match other folders. `WITH RECURSIVE` walks down the tree as in
    /// `foldersInside`.
    static let pathsBelowSQL = """
        WITH RECURSIVE below(folder_id, path) AS (
            SELECT id, display_path FROM folders WHERE id = ?
            UNION ALL
            SELECT folders.id, below.path || '/' || folders.display_name
            FROM folders JOIN below ON folders.parent_id = below.folder_id
        )
        SELECT folder_id, path FROM below
        """

    /// Whether the catalog has any item directly in this folder.
    static func hasItems(_ db: Database, inFolder folderID: Int64) throws -> Bool {
        try Bool.fetchOne(
            db.cachedStatement(sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE folder_id = ?)"),
            arguments: [folderID]
        ) ?? false
    }

    /// Applies the stop rule to a folder that is still `indexing`.
    static func stopIndexing(_ db: Database, _ folder: Folder) throws {
        var stopped = folder
        try stopped.stopIndexing(hasItems: try hasItems(db, inFolder: folder.id))
        try saveFolderIndexState(db, stopped)
    }

    /// Validates and decodes one stored folder row.
    /// - Parameter parentPath: The path of the folder it is in, if that is known. It only saves time:
    ///   the row gets the same checks without it.
    static func decodeFolder(_ row: Row, parentPath: RelativePath? = nil) throws -> Folder {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let parentID: Int64? = row["parent_id"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let stateRaw: String = row["index_state"]
        let colorLabelRaw: String? = row["color_label"]
        let lastCheckedAt: Int64? = row["last_checked_at"]
        var listedModifiedAt: Int64? = row["listed_modified_at"]
        let failureRaw: String? = row["failure"]
        let isMissing: Bool = row["is_missing"]
        let otherName: String? = row["other_name"]
        let isChosen: Bool = row["is_chosen"]
        let subfoldersKnown: Bool = row["subfolders_known"]

        let path: RelativePath
        do {
            path = if let parentPath {
                try RelativePath(displayPath, inside: parentPath)
            } else {
                try RelativePath(displayPath)
            }
        } catch {
            throw CatalogError.invalidStoredData
        }
        // Stored columns must already be canonical and self-consistent; never
        // silently repair malformed data read from the catalog.
        guard path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              var indexState = IndexState(rawValue: stateRaw) else {
            throw CatalogError.invalidStoredData
        }
        let colorLabel: Label?
        if let colorLabelRaw {
            guard let decoded = Label(rawValue: colorLabelRaw) else {
                throw CatalogError.invalidStoredData
            }
            colorLabel = decoded
        } else {
            colorLabel = nil
        }
        let failure: FolderFailure?
        if let failureRaw {
            guard let decoded = FolderFailure(rawValue: failureRaw) else {
                throw CatalogError.invalidStoredData
            }
            failure = decoded
        } else {
            failure = nil
        }
        // No `CHECK` refuses an indexed folder that was never checked, but nobody knows whether
        // the catalog has everything in it. As a stale one it is indexed again, and the library
        // stays readable.
        if indexState == .indexed, lastCheckedAt == nil, failure == nil, !isMissing {
            indexState = .stale
            listedModifiedAt = nil
        }
        do {
            return try Folder(
                id: id,
                volumeID: volumeID,
                parentID: parentID,
                path: path,
                indexState: indexState,
                colorLabel: colorLabel,
                lastCheckedAt: lastCheckedAt,
                listedModifiedAt: listedModifiedAt,
                failure: failure,
                isMissing: isMissing,
                otherName: otherName,
                isChosen: isChosen,
                subfoldersKnown: subfoldersKnown
            )
        } catch {
            // Facts that contradict each other.
            throw CatalogError.invalidStoredData
        }
    }

    /// Marks a folder completely indexed at `checkedAt`.
    public func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder {
        try changeFolder(folderID: folderID) { try $0.finishIndexing(at: checkedAt) }
    }

    /// Records that a scheduled rescan finished a folder at `checkedAt`.
    public func recordFolderCheck(folderID: Int64, checkedAt: Int64, listedModifiedAt: Int64?) throws -> Folder {
        try changeFolder(folderID: folderID) {
            try $0.recordRescan(at: checkedAt, listedModifiedAt: listedModifiedAt)
        }
    }

    /// Records why a folder couldn't be read, and stops indexing it and
    /// everything inside it.
    public func recordFolderFailure(
        folderID: Int64,
        failure: FolderFailure
    ) throws -> Set<Int64> {
        try writeCatalog { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT \(Self.folderColumns) FROM folders WHERE id = ?",
                arguments: [folderID]
            ) else {
                throw CatalogError.folderNotFound(folderID)
            }
            var folder = try Self.decodeFolder(row)
            try folder.failIndexing(
                failure,
                hasItems: try Self.hasItems(db, inFolder: folderID)
            )
            try Self.saveFolderIndexState(db, folder)

            let inside = try Self.foldersInside(db, folderID).filter { $0.indexState == .indexing }
            for subfolder in inside {
                try Self.stopIndexing(db, subfolder)
            }
            return Set(inside.map(\.id))
        }
    }

    /// Marks a folder and everything inside it missing, but at most so many photos and folders
    /// (`CatalogWriter.markFolderMissing`).
    public func markFolderMissing(folderID: Int64, limit: Int = .max) throws -> Bool {
        try writeCatalog { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT \(Self.folderColumns) FROM folders WHERE id = ?",
                arguments: [folderID]
            ) else {
                throw CatalogError.folderNotFound(folderID)
            }
            let folder = try Self.decodeFolder(row)
            // Before anything inside it goes missing.
            guard !folder.isRoot else {
                throw CatalogError.invalidFolder
            }
            var left = max(1, limit)
            return try markMissing(db, folder, in: folderID, left: &left)
        }
    }

    /// Goes from the inside out: the folders in this one, then its photos, then the folder itself. So
    /// nothing is ever present inside a missing folder, and whoever is told to go on needs to remember
    /// nothing: what is left is still present. That is also so if somebody adds a folder in between.
    ///
    /// - Parameters:
    ///   - topID: The folder that this began with.
    ///   - left: How many photos and folders may still change.
    /// - Returns: Whether the folder is missing now, with everything inside it.
    private func markMissing(_ db: Database, _ folder: Folder, in topID: Int64, left: inout Int) throws -> Bool {
        // The next step begins here. Nothing in this folder is missing yet, so it keeps its state.
        guard left > 0 else { return false }
        for row in try Row.fetchAll(
            db.cachedStatement(sql: """
                SELECT \(Self.folderColumns)
                FROM folders WHERE parent_id = ? AND is_missing = 0 ORDER BY id LIMIT ?
                """),
            arguments: [folder.id, left]
        ) {
            let inner = try Self.decodeFolder(row, parentPath: folder.path)
            // Damaged data: this would never end.
            guard inner.id != topID else {
                throw CatalogError.invalidStoredData
            }
            guard try markMissing(db, inner, in: topID, left: &left) else {
                return false
            }
        }
        left -= try markMediaItemsMissing(db, inFolder: folder.id, limit: left)
        var changed = folder
        guard left > 0 else {
            // Perhaps only some of its photos are missing. If chidori quits now and the folder comes back, a
            // check has to list it, although the folder's time says that nothing has changed.
            if folder.indexState == .indexed {
                try changed.markStale()
                try Self.saveFolderIndexState(db, changed)
            }
            return false
        }
        left -= 1
        try changed.markMissing(hasItems: try Self.hasItems(db, inFolder: folder.id))
        try Self.saveFolderIndexState(db, changed)
        try db.cachedStatement(sql: "UPDATE folders SET other_name = NULL WHERE id = ? AND other_name IS NOT NULL")
            .execute(arguments: [folder.id])
        return true
    }

    public func foldersInside(folderID: Int64) throws -> [Folder] {
        try readCatalog { db in
            let inside = try Self.foldersInside(db, folderID)
            // Following the parents upward has to end at the root folder.
            guard !inside.contains(where: { $0.id == folderID }) else {
                throw CatalogError.invalidStoredData
            }
            return inside
        }
    }

    /// Reads all folders inside a folder, at any depth.
    ///
    /// `WITH RECURSIVE` walks down the tree: it starts with the direct
    /// subfolders and adds theirs until none are left.
    private static func foldersInside(_ db: Database, _ folderID: Int64) throws -> [Folder] {
        try Row.fetchAll(
            db,
            sql: """
                WITH RECURSIVE inside(folder_id) AS (
                    SELECT id FROM folders WHERE parent_id = ?
                    UNION
                    SELECT folders.id FROM folders
                    JOIN inside ON folders.parent_id = inside.folder_id
                )
                SELECT \(folderColumns)
                FROM folders
                WHERE id IN (SELECT folder_id FROM inside)
                """,
            arguments: [folderID]
        ).map { try decodeFolder($0) }
    }

    /// Reads whether any folder is missing.
    public func hasMissingFolders() throws -> Bool {
        try readCatalog { try Self.hasMissingFolders($0) }
    }

    private static func hasMissingFolders(_ db: Database) throws -> Bool {
        try Row.fetchOne(db, sql: "SELECT 1 FROM folders WHERE is_missing = 1 LIMIT 1") != nil
    }

    /// Reads which missing folders have items directly inside them.
    public func missingFolderIDsWithItems() throws -> Set<Int64> {
        try readCatalog { db in
            Set(try Int64.fetchAll(
                db,
                sql: """
                    SELECT id FROM folders
                    WHERE is_missing = 1
                      AND EXISTS (SELECT 1 FROM media_items WHERE folder_id = folders.id)
                    """
            ))
        }
    }

    /// Marks a folder stale through the legal state table (for example after
    /// a failed rescan or detected external change).
    public func markFolderStale(folderID: Int64) throws -> Folder {
        try changeFolder(folderID: folderID) { try $0.markStale() }
    }

    /// Loads one folder, applies a change that the domain validates, and saves
    /// its state, all in one transaction. `inout` lets the closure change the
    /// folder in place.
    private func changeFolder(
        folderID: Int64,
        _ change: (inout Folder) throws -> Void
    ) throws -> Folder {
        try writeCatalog { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT \(Self.folderColumns)
                    FROM folders WHERE id = ? LIMIT 1
                    """,
                arguments: [folderID]
            ) else {
                throw CatalogError.folderNotFound(folderID)
            }
            var folder = try Self.decodeFolder(row)
            try change(&folder)
            try Self.saveFolderIndexState(db, folder)
            return folder
        }
    }

    /// Reads one folder by ID, validating canonical path columns on read-back.
    public func folder(id: Int64) throws -> Folder? {
        try readCatalog { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT \(Self.folderColumns)
                    FROM folders WHERE id = ? LIMIT 1
                    """,
                arguments: [id]
            ) else {
                return nil
            }
            return try Self.decodeFolder(row)
        }
    }

    /// Reads direct child folders of one parent ordered by ID using an indexed
    /// parent lookup, so a rescan does not load the whole folder table.
    public func childFolders(parentID: Int64) throws -> [Folder] {
        try readCatalog { try Self.fetchChildFolders($0, parentID: parentID) }
    }

    private static func fetchChildFolders(_ db: Database, parentID: Int64) throws -> [Folder] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(Self.folderColumns)
                FROM folders WHERE parent_id = ? ORDER BY id
                """,
            arguments: [parentID]
        )
        return try rows.map { try decodeFolder($0) }
    }

    /// Registers a discovered child folder idempotently.
    ///
    /// If `(volume, canonical path)` already exists, `Folder.markFound` decides
    /// whether its state changes. Otherwise this inserts a new child, which is
    /// chosen if its parent is. Parent existence, same-volume membership, direct
    /// child path shape and that the parent isn't missing are validated before
    /// anything is saved.
    public func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        otherName: String?,
        foundBy finder: FolderFinder
    ) throws -> Folder {
        try writeCatalog { db in
            try Self.upsertFolder(
                db,
                volumeID: volumeID,
                parentID: parentID,
                path: path,
                otherName: otherName,
                foundBy: finder
            )
        }
    }

    /// Adds the subfolders that a listing of a folder shows, and remembers that
    /// its subfolders are known. Known ones stay as they are, except that those
    /// that were empty may be listed again.
    public func addSubfolders(
        _ listed: [ListedSubfolder],
        ifUnchanged earlier: FolderWithSubfolders
    ) throws -> FolderWithSubfolders? {
        let folderID = earlier.folder.id
        return try writeCatalog { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT \(Self.folderColumns) FROM folders WHERE id = ?",
                arguments: [folderID]
            ) else {
                throw CatalogError.folderNotFound(folderID)
            }
            var folder = try Self.decodeFolder(row)
            // In the same transaction as the writes, so that nothing can be saved in between.
            let children = try Self.fetchChildFolders(db, parentID: folderID)
            let now = FolderWithSubfolders(folder: folder, subfolders: children.filter { !$0.isMissing })
            guard now.isUnchanged(since: earlier) else {
                return nil
            }
            try folder.markSubfoldersKnown()
            try Self.saveFolderIndexState(db, folder)

            try db.execute(
                sql: """
                    UPDATE folders SET subfolders_known = 0
                    WHERE parent_id = ? AND index_state = 'notIndexed' AND subfolders_known = 1
                      AND NOT EXISTS (
                        SELECT 1 FROM folders AS inside
                        WHERE inside.parent_id = folders.id AND inside.is_missing = 0
                      )
                    """,
                arguments: [folderID]
            )
            let known = Set(children.map(\.path.canonicalKey))
            for subfolder in listed where !known.contains(subfolder.path.canonicalKey) {
                _ = try Self.upsertFolder(
                    db,
                    volumeID: folder.volumeID,
                    parentID: folderID,
                    path: subfolder.path,
                    otherName: subfolder.otherName,
                    foundBy: .other
                )
            }
            return FolderWithSubfolders(
                folder: folder,
                subfolders: try Self.fetchChildFolders(db, parentID: folderID)
                    .filter { !$0.isMissing }
            )
        }
    }

    static func upsertFolder(
        _ db: Database,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        otherName: String? = nil,
        foundBy finder: FolderFinder
    ) throws -> Folder {
        if let row = try Row.fetchOne(
            db,
            sql: """
                SELECT \(Self.folderColumns)
                FROM folders WHERE volume_id = ? AND canonical_key = ? LIMIT 1
                """,
            arguments: [volumeID, path.canonicalKey]
        ) {
            var existing = try decodeFolder(row)
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            let isRespelled = !existing.path.hasSameDisplaySpelling(as: path)
            // Only the root folder is in no other one, and it can't be respelled.
            if parentID != nil || isRespelled {
                try requireParent(db, id: parentID, of: path, volumeID: volumeID)
            }
            // `existing` may have left out the second name in the row.
            let hasOldName = existing.otherName == nil && row["other_name"] != nil
            if hasOldName || !existing.isListed(as: path, otherName: otherName) {
                try existing.updateNames(path: path, otherName: otherName)
                try saveFolderNames(db, existing, isRespelled: isRespelled)
            }
            let known = existing
            try existing.markFound(by: finder)
            if existing != known {
                try saveFolderIndexState(db, existing)
            }
            return existing
        }

        let parent = try requireParent(db, id: parentID, of: path, volumeID: volumeID)
        try db.execute(
            sql: """
                INSERT INTO folders
                    (volume_id, parent_id, display_name, display_path,
                     canonical_key, other_name, index_state, is_chosen)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                volumeID,
                parentID,
                path.lastComponent,
                path.displayPath,
                path.canonicalKey,
                otherName,
                finder.stateOfNewFolder.rawValue,
                parent.isChosen,
            ]
        )
        return try Folder(
            id: db.lastInsertedRowID,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: finder.stateOfNewFolder,
            otherName: otherName,
            isChosen: parent.isChosen
        )
    }

    /// Returns the folder `id`, or throws unless it exists on the volume, isn't
    /// missing, and `path` is directly inside it, in the spelling the catalog has
    /// for it.
    @discardableResult
    static func requireParent(
        _ db: Database,
        id: Int64?,
        of path: RelativePath,
        volumeID: Int64
    ) throws -> Folder {
        guard let id else {
            throw CatalogError.invalidFolder
        }
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT \(Self.folderColumns) FROM folders WHERE id = ?",
            arguments: [id]
        ) else {
            throw CatalogError.folderNotFound(id)
        }
        let parent = try decodeFolder(row)
        guard parent.volumeID == volumeID,
              path.isDirectChild(of: parent.path) else {
            throw CatalogError.invalidFolder
        }
        try parent.checkContentsCanBePresent()
        return parent
    }
}
