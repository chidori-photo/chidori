import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's

/// Test-only helper for adding folders directly to either catalog adapter.
protocol FolderTestSeeding {
    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder
    /// Marks a folder missing. Nothing in the app does this yet (#108).
    func markFolderMissing(_ folderID: Int64) throws
}


protocol MediaTestSeeding {
    func setContentFingerprint(
        folderID: Int64,
        canonicalKey: String,
        fingerprint: ContentFingerprint
    ) throws
}


extension CatalogDatabase: MediaTestSeeding {
    func setContentFingerprint(
        folderID: Int64,
        canonicalKey: String,
        fingerprint: ContentFingerprint
    ) throws {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE media_items SET quick_hash = ?
                    WHERE folder_id = ? AND canonical_name = ?
                    """,
                arguments: [
                    CatalogDatabase.quickHash(of: fingerprint),
                    folderID,
                    CatalogDatabase.canonicalName(of: try RelativePath(canonicalKey)),
                ]
            )
        }
    }
}

extension CatalogDatabase: FolderTestSeeding {
    func markFolderMissing(_ folderID: Int64) throws {
        try write { db in
            try db.execute(
                sql: "UPDATE folders SET is_missing = 1 WHERE id = ?",
                arguments: [folderID]
            )
        }
    }

    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder {
        let relative = try RelativePath(path)
        return try write { db in
            let volumeID: Int64
            if let parentID {
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE id = ? LIMIT 1",
                    arguments: [parentID]
                ) else {
                    throw CatalogError.folderNotFound(parentID)
                }
                volumeID = row["volume_id"]
            } else {
                guard let id = try Int64.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE parent_id IS NULL LIMIT 1"
                ) else {
                    throw CatalogError.rootFolderNotFound
                }
                volumeID = id
            }
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    volumeID,
                    parentID,
                    relative.lastComponent,
                    relative.displayPath,
                    relative.canonicalKey,
                    indexState.rawValue,
                ]
            )
            return Folder(
                id: db.lastInsertedRowID,
                volumeID: volumeID,
                parentID: parentID,
                path: relative,
                indexState: indexState
            )
        }
    }
}
