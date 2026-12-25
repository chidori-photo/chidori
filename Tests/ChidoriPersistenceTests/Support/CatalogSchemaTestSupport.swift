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
    quickHash: Data? = nil
) throws {
    try db.execute(
        sql: """
            INSERT INTO media_items
                (folder_id, kind, display_name, canonical_name,
                 file_size, modified_at, date_added, quick_hash)
            VALUES (?, ?, ?, ?, 1234, 1000, 1000, ?)
            """,
        arguments: [folderID, kind, displayName, canonicalName, quickHash]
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

/// Folders and items that are present inside a missing folder. Catalogs up to number 9 may
/// hold that, but nothing can save it anymore (#509). Needs a volume and a root folder.
///
/// Trip (3) and Trip/Gone (8) are missing. Inside them, folders 4 to 7 and 9 and items 11 to
/// 17 are present. Folder 2 and items 1 and 2 are outside. The job was running when chidori
/// crashed.
let presentInsideMissingFolders = """
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name,
         index_state, last_checked_at, failure, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (2, 1, 1, 'Here', 'Library/Here', 'library/here', 'HERE', 'indexing', 5, NULL, 0, 1, 1, 'red'),
        (3, 1, 1, 'Trip', 'Library/Trip', 'library/trip', NULL, 'stale', 5, NULL, 1, 0, 1, 'green'),
        (4, 1, 3, 'Day', 'Library/Trip/Day', 'library/trip/day', 'DAY', 'indexed', 5, NULL, 0, 1, 1, 'blue'),
        (5, 1, 4, 'Items', 'Library/Trip/Day/Items', 'library/trip/day/items', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL),
        (6, 1, 4, 'Again', 'Library/Trip/Day/Again', 'library/trip/day/again', NULL, 'indexing', 6, NULL, 0, 1, 1, NULL),
        (7, 1, 3, 'Empty', 'Library/Trip/Empty', 'library/trip/empty', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL),
        (8, 1, 3, 'Gone', 'Library/Trip/Gone', 'library/trip/gone', NULL, 'notIndexed', NULL, NULL, 1, 0, 0, NULL),
        (9, 1, 8, 'Bad', 'Library/Trip/Gone/Bad', 'library/trip/gone/bad', NULL, 'stale', 7, 'timedOut', 0, 1, 1, 'purple');
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'a.jpg', 'a.jpg', 'A.jpg', 100, 40, 30, 6, NULL, NULL, 10, 1, 2, zeroblob(32), 0, 0, 'red'),
        (2, 2, 'photo', 'b.jpg', 'b.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 10, 1, 2, NULL, 1, 0, 'blue'),
        (11, 3, 'photo', 'new.jpg', 'new.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 11, 1, 2, zeroblob(32), 0, 1, NULL),
        (12, 3, 'photo', 'c.jpg', 'c.jpg', 'C.jpg', 100, 40, 30, 6, NULL, NULL, 12, 1, 3, zeroblob(32), 0, 0, 'yellow'),
        (13, 3, 'photo', 'c.jpg', 'c.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 13, 1, 4, NULL, 1, 0, 'green'),
        (14, 4, 'video', 'd.mov', 'd.mov', NULL, 200, 40, 30, NULL, 5000, 'hvc1', 14, 1, 5, zeroblob(32), 0, 0, NULL),
        (15, 5, 'photo', 'e.jpg', 'e.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 15, 1, 6, NULL, 0, 1, 'purple'),
        (16, 9, 'unsupported', 'f.raw', 'f.raw', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 16, 1, 7, NULL, 0, 0, 'red'),
        (17, 4, 'photo', 'g.jpg', 'g.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 17, 1, 8, NULL, 0, 1, NULL);
    INSERT INTO keywords (id, parent_id, name, canonical_name)
    VALUES (1, NULL, 'Italy', 'italy'), (2, 1, 'Rome', 'rome');
    INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 2), (11, 1), (12, 2), (14, 1), (14, 2), (16, 2);
    INSERT INTO index_jobs (id, scope_kind, status) VALUES (1, 'folders', 'running');
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 2), (1, 5), (1, 7);
    """
