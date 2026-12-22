import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder, root-folder and folder-state persistence for `CatalogDatabase`.
extension CatalogDatabase {
    /// Reads the catalog's single root folder, if one has been added.
    public func rootFolder() throws -> RootFolder? {
        do {
            return try dbQueue.read { db in
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders WHERE parent_id IS NULL LIMIT 1
                        """
                )
                guard let row else {
                    return nil
                }
                let folder = try Self.decodeFolder(row)
                return RootFolder(
                    id: folder.id,
                    volumeID: folder.volumeID,
                    path: folder.path,
                    indexState: folder.indexState
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads every known folder, including the root, ordered by catalog ID.
    public func folders() throws -> [Folder] {
        do {
            return try dbQueue.read { db in
                try Self.fetchFolders(db)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads the folders that couldn't be read, in path order.
    public func failedFolders() throws -> [Folder] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders
                        WHERE failure IS NOT NULL AND is_missing = 0
                        ORDER BY canonical_key
                        """
                )
                return try rows.map { try Self.decodeFolder($0) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Groups the index states of all folders that aren't missing into counts
    /// without loading rows.
    public func folderIndexStateCounts() throws -> [IndexState: Int] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT index_state, COUNT(*) AS folder_count
                        FROM folders
                        WHERE is_missing = 0
                        GROUP BY index_state
                        """
                )
                var counts: [IndexState: Int] = [:]
                for row in rows {
                    let stateValue: DatabaseValue = row["index_state"]
                    let countValue: DatabaseValue = row["folder_count"]
                    guard let rawState = String.fromDatabaseValue(stateValue),
                          let state = IndexState(rawValue: rawState),
                          let count = Int.fromDatabaseValue(countValue),
                          count >= 0,
                          counts[state] == nil else {
                        throw CatalogError.invalidStoredData
                    }
                    counts[state] = count
                }
                return counts
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    static let nameConflictsSQL = "SELECT 1"
    static let pathsBelowSQL = "SELECT * FROM folders WHERE id <> ?"
    static let respellItemsSQL = "SELECT * FROM media_items WHERE id <> ?"

    /// The columns `decodeFolder` needs, for the `SELECT` of every folder query.
    static let folderColumns = """
        id, volume_id, parent_id, display_name, display_path, canonical_key,
        index_state, color_label, last_checked_at, failure, is_missing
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
        return try rows.map { try decodeFolder($0) }
    }

    /// Persists a folder's already-validated index state, last check and
    /// failure inside a transaction. They change together, because a `CHECK`
    /// allows a failure only with some states.
    static func saveFolderIndexState(_ db: Database, _ folder: Folder) throws {
        try db.execute(
            sql: """
                UPDATE folders SET index_state = ?, last_checked_at = ?, failure = ?
                WHERE id = ?
                """,
            arguments: [
                folder.indexState.rawValue,
                folder.lastCheckedAt,
                folder.failure?.rawValue,
                folder.id,
            ]
        )
    }

    /// Whether the catalog has any item directly in this folder.
    static func hasItems(_ db: Database, inFolder folderID: Int64) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE folder_id = ?)",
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
    static func decodeFolder(_ row: Row) throws -> Folder {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let parentID: Int64? = row["parent_id"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let stateRaw: String = row["index_state"]
        let colorLabelRaw: String? = row["color_label"]
        let lastCheckedAt: Int64? = row["last_checked_at"]
        let failureRaw: String? = row["failure"]
        let isMissing: Bool = row["is_missing"]

        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        // Stored columns must already be canonical and self-consistent; never
        // silently repair malformed data read from the catalog. Schema v1 fixes
        // the root folder to id 1 with no parent.
        guard id > 0,
              volumeID > 0,
              path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              (parentID == nil) == (id == 1),
              parentID.map({ $0 > 0 && $0 != id }) ?? true,
              let indexState = IndexState(rawValue: stateRaw) else {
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
        return Folder(
            id: id,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState,
            colorLabel: colorLabel,
            lastCheckedAt: lastCheckedAt,
            failure: failure,
            isMissing: isMissing
        )
    }

    /// Marks a folder completely indexed at `checkedAt`.
    public func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder {
        try changeFolder(folderID: folderID) { try $0.finishIndexing(at: checkedAt) }
    }

    /// Records why a folder couldn't be read, and stops indexing it and
    /// everything inside it.
    public func recordFolderFailure(
        folderID: Int64,
        failure: FolderFailure
    ) throws -> Set<Int64> {
        do {
            return try dbQueue.write { db in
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

                // `WITH RECURSIVE` walks down the tree: it starts with the
                // direct subfolders and adds theirs until none are left.
                let inside = try Row.fetchAll(
                    db,
                    sql: """
                        WITH RECURSIVE inside(folder_id) AS (
                            SELECT id FROM folders WHERE parent_id = ?
                            UNION
                            SELECT folders.id FROM folders
                            JOIN inside ON folders.parent_id = inside.folder_id
                        )
                        SELECT \(Self.folderColumns)
                        FROM folders
                        WHERE id IN (SELECT folder_id FROM inside) AND index_state = 'indexing'
                        """,
                    arguments: [folderID]
                ).map { try Self.decodeFolder($0) }
                for subfolder in inside {
                    try Self.stopIndexing(db, subfolder)
                }
                return Set(inside.map(\.id))
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Marks a folder stale through the legal state table (for example after
    /// a failed rescan or detected external change).
    public func markFolderStale(folderID: Int64) throws -> Folder {
        try changeFolder(folderID: folderID) { try $0.transitionIndexState(to: .stale) }
    }

    /// Loads one folder, applies a change that the domain validates, and saves
    /// its state, all in one transaction. `inout` lets the closure change the
    /// folder in place.
    private func changeFolder(
        folderID: Int64,
        _ change: (inout Folder) throws -> Void
    ) throws -> Folder {
        do {
            return try dbQueue.write { db in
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
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads one folder by ID, validating canonical path columns on read-back.
    public func folder(id: Int64) throws -> Folder? {
        do {
            return try dbQueue.read { db in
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
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads direct child folders of one parent ordered by ID using an indexed
    /// parent lookup, so a rescan does not load the whole folder table.
    public func childFolders(parentID: Int64) throws -> [Folder] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders WHERE parent_id = ? ORDER BY id
                        """,
                    arguments: [parentID]
                )
                return try rows.map { try Self.decodeFolder($0) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Registers a discovered child folder idempotently.
    ///
    /// If `(volume, canonical path)` already exists, it keeps its state, so
    /// indexing never resets a folder. The only exception is a folder that is
    /// `notIndexed`: an index job that finds it passes `.indexing` and indexes
    /// it too, unless it failed or is missing. Otherwise this inserts a new
    /// child with `indexState`. Parent existence, same-volume membership and
    /// direct child path shape are validated before inserting.
    public func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        otherName: String?,
        indexState: IndexState
    ) throws -> Folder {
        do {
            return try dbQueue.write { db in
                try Self.upsertFolder(
                    db,
                    volumeID: volumeID,
                    parentID: parentID,
                    path: path,
                    indexState: indexState
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    static func upsertFolder(
        _ db: Database,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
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
            guard existing.path.hasSameDisplaySpelling(as: path) else {
                throw CatalogError.pathCollision(
                    volumeID: volumeID,
                    canonicalKey: path.canonicalKey
                )
            }
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            if indexState == .indexing,
               existing.indexState == .notIndexed,
               existing.failure == nil,
               !existing.isMissing {
                try existing.transitionIndexState(to: .indexing)
                try saveFolderIndexState(db, existing)
            }
            return existing
        }

        guard let parentID else {
            throw CatalogError.invalidFolder
        }
        guard let parentRow = try Row.fetchOne(
            db,
            sql: """
                SELECT \(Self.folderColumns)
                FROM folders WHERE id = ? LIMIT 1
                """,
            arguments: [parentID]
        ) else {
            throw CatalogError.folderNotFound(parentID)
        }
        let parent = try decodeFolder(parentRow)
        guard parent.volumeID == volumeID,
              path.isDirectChild(of: parent.path) else {
            throw CatalogError.invalidFolder
        }

        try db.execute(
            sql: """
                INSERT INTO folders
                    (root_id, volume_id, parent_id, display_name, display_path,
                     canonical_key, index_state)
                VALUES (1, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                volumeID,
                parentID,
                path.lastComponent,
                path.displayPath,
                path.canonicalKey,
                indexState.rawValue,
            ]
        )
        return Folder(
            id: db.lastInsertedRowID,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState
        )
    }

}
