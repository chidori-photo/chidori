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
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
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

    /// Groups persisted folder index states into counts without loading rows.
    public func folderIndexStateCounts() throws -> [IndexState: Int] {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT index_state, COUNT(*) AS folder_count
                        FROM folders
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

    /// Reads all folder rows inside an existing transaction.
    static func fetchFolders(_ db: Database) throws -> [Folder] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state, color_label
                FROM folders ORDER BY id
                """
        )
        return try rows.map { try decodeFolder($0) }
    }

    /// Persists a folder's already-validated index state inside a transaction.
    static func saveFolderIndexState(_ db: Database, _ folder: Folder) throws {
        try db.execute(
            sql: "UPDATE folders SET index_state = ? WHERE id = ?",
            arguments: [folder.indexState.rawValue, folder.id]
        )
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
        return Folder(
            id: id,
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState,
            colorLabel: colorLabel
        )
    }

    /// Marks a folder fully indexed through the legal `indexing -> indexed` move.
    public func markFolderIndexed(folderID: Int64, checkedAt: Int64) throws -> Folder {
        try transitionFolder(folderID: folderID, to: .indexed)
    }

    /// Stub: failures aren't recorded yet.
    public func recordFolderFailure(
        folderID: Int64,
        failure: FolderFailure
    ) throws -> Set<Int64> {
        []
    }

    /// Stub: jobs can't be abandoned yet.
    public func abandonActiveIndexJob() throws -> IndexJob? {
        nil
    }

    /// Marks a folder stale through the legal state table (for example after
    /// a failed rescan or detected external change).
    public func markFolderStale(folderID: Int64) throws -> Folder {
        try transitionFolder(folderID: folderID, to: .stale)
    }

    private func transitionFolder(folderID: Int64, to state: IndexState) throws -> Folder {
        do {
            return try dbQueue.write { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    throw CatalogError.folderNotFound(folderID)
                }
                var folder = try Self.decodeFolder(row)
                try folder.transitionIndexState(to: state)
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
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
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
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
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
    /// If `(volume, canonical path)` already exists, returns it unchanged so
    /// indexing never resets a folder's state; otherwise inserts a new child
    /// with `indexState`. Parent existence, same-volume membership and direct
    /// child path shape are validated before inserting.
    public func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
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
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state, color_label
                FROM folders WHERE volume_id = ? AND canonical_key = ? LIMIT 1
                """,
            arguments: [volumeID, path.canonicalKey]
        ) {
            let existing = try decodeFolder(row)
            guard existing.path.hasSameDisplaySpelling(as: path) else {
                throw CatalogError.pathCollision(
                    volumeID: volumeID,
                    canonicalKey: path.canonicalKey
                )
            }
            guard existing.parentID == parentID else {
                throw CatalogError.invalidFolder
            }
            return existing
        }

        guard let parentID else {
            throw CatalogError.invalidFolder
        }
        guard let parentRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state, color_label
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
