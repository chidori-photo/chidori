import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

func makeDatabase() throws -> CatalogDatabase {
    try CatalogDatabase(path: ":memory:")
}

func insertVolume(
    _ db: Database,
    id: Int64 = 1,
    key: String = "nas.local/photos",
    kind: String = "network"
) throws {
    try db.execute(
        sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (?, ?, ?)",
        arguments: [id, key, kind]
    )
}

func insertRootFolder(
    _ db: Database,
    volumeID: Int64 = 1,
    indexState: String = "notIndexed"
) throws {
    try db.execute(
        sql: """
            INSERT INTO folders
                (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (?, NULL, 'Library', 'Library', 'library', ?)
            """,
        arguments: [volumeID, indexState]
    )
}

func insertMediaItem(
    _ db: Database,
    folderID: Int64 = 1,
    kind: String = "photo",
    displayName: String = "IMG_0001.JPG",
    canonicalName: String = "img_0001.jpg",
    randomKey: Int64 = 42,
    quickHash: Data? = nil
) throws {
    try db.execute(
        sql: """
            INSERT INTO media_items
                (folder_id, kind, display_name, canonical_name, random_key,
                 file_size, modified_at, date_added, quick_hash)
            VALUES (?, ?, ?, ?, ?, 1234, 1000, 1000, ?)
            """,
        arguments: [folderID, kind, displayName, canonicalName, randomKey, quickHash]
    )
}

func insertIndexJob(
    _ db: Database,
    scopeKind: String = "everything",
    status: String = "queued"
) throws -> Int64 {
    try db.execute(
        sql: "INSERT INTO index_jobs (scope_kind, status) VALUES (?, ?)",
        arguments: [scopeKind, status]
    )
    return db.lastInsertedRowID
}

/// How SQLite would run a query, one line per step: `SEARCH` finds rows through
/// an index, `SCAN` reads all of them, and `TEMP B-TREE` sorts them.
func queryPlan(
    _ db: Database,
    _ sql: String,
    arguments: StatementArguments = StatementArguments()
) throws -> [String] {
    try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
        .map { $0["detail"] as String }
}
