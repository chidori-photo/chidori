// Covers schema v8 in features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

private func makeLibrary() throws -> CatalogDatabase {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders
                (volume_id, parent_id, display_name, display_path, canonical_key)
            VALUES (1, 1, 'A', 'Library/A', 'library/a')
            """)
    }
    return database
}

@Test(arguments: [
    "failure = 'unreadable', index_state = 'notIndexed'",
    "failure = 'permissionDenied', index_state = 'stale'",
    "failure = 'timedOut', index_state = 'stale'",
    "is_missing = 1, index_state = 'notIndexed'",
    "is_missing = 1, index_state = 'stale'",
    "subfolders_known = 1, other_name = 'a', last_checked_at = 5",
])
func folderAcceptsFactsThatFitItsState(change: String) throws {
    let database = try makeLibrary()
    try database.write { db in
        try db.execute(sql: "UPDATE folders SET \(change) WHERE id = 2")
    }
    #expect(try database.folder(id: 2) != nil)
}

@Test(arguments: [
    "failure = 'broken'",
    "failure = 'unreadable', index_state = 'indexing'",
    "failure = 'unreadable', index_state = 'indexed'",
    "is_missing = 2",
    "is_missing = 1, index_state = 'indexing'",
    "is_missing = 1, index_state = 'indexed'",
    "subfolders_known = 2",
    "other_name = ''",
])
func folderRefusesFactsThatContradictItsState(change: String) throws {
    let database = try makeLibrary()
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET \(change) WHERE id = 2")
        }
    }
}

@Test func rootFolderCannotBeMissing() throws {
    let database = try makeLibrary()
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET is_missing = 1 WHERE id = 1")
        }
    }
}

@Test func volumeRemembersItsLastRescan() throws {
    let database = try makeLibrary()
    let time = try database.write { db in
        try db.execute(sql: "UPDATE volumes SET last_rescan_at = 1234")
        return try Int64.fetchOne(db, sql: "SELECT last_rescan_at FROM volumes")
    }
    #expect(time == 1_234)
}

@Test func missingAndPresentItemsCanShareAPathButTwoPresentOnesCannot() throws {
    let database = try makeLibrary()
    func markMissing(_ id: Int64) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?", arguments: [id])
        }
    }
    try database.write { try insertMediaItem($0) }
    #expect(throws: DatabaseError.self) {
        try database.write { try insertMediaItem($0) }
    }

    try markMissing(1)
    try database.write { try insertMediaItem($0) }
    let ids = try database.mediaItems(inFolder: 1).map(\.id)
    #expect(ids.count == 2)
    #expect(throws: DatabaseError.self) {
        try database.write { db in
            try db.execute(sql: "UPDATE media_items SET is_missing = 0 WHERE id = 1")
        }
    }
    // Several missing items can share it too.
    try markMissing(try #require(ids.last))
    try database.write { try insertMediaItem($0) }
    #expect(try database.mediaItems(inFolder: 1).filter(\.isMissing).count == 2)
}

private func draft(size: Int64) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: 1,
        folderID: 1,
        kind: .unsupported,
        path: try RelativePath("Library/IMG_0001.JPG"),
        randomKey: try #require(RandomKey(9)),
        metadata: .unsupported,
        fileSize: size,
        modifiedAt: 2_000,
        dateAdded: 2_000
    )
}

@Test func indexingAPathSharedWithAMissingItemUpdatesThePresentOne() throws {
    let database = try makeLibrary()
    try database.write { db in
        // The missing item is the newer one, so its ID can't decide.
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1")
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1 WHERE id = 2")
        try db.execute(sql: "UPDATE media_items SET is_missing = 0 WHERE id = 1")
    }

    try database.upsertMediaItems([draft(size: 777)])

    let items = try database.mediaItems(inFolder: 1)
    #expect(items.map(\.isMissing) == [false, true])
    #expect(items.map(\.fileSize) == [777, 1_234])
}

@Test func indexingThePathOfAMissingItemBringsItBack() throws {
    let database = try makeLibrary()
    try database.write { db in
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET is_missing = 1")
    }

    try database.upsertMediaItems([draft(size: 777)])

    let items = try database.mediaItems(inFolder: 1)
    #expect(items.map(\.id) == [1])
    #expect(items.map(\.isMissing) == [false])
    #expect(items.map(\.fileSize) == [777])
}

@Test func pathAndSizeLookupsUseAnIndex() throws {
    let database = try makeLibrary()
    let queries = [
        "SELECT id FROM media_items WHERE volume_id = 1 AND canonical_key = 'a' AND is_missing = 0":
            "idx_media_items_present_path",
        "SELECT id FROM media_items WHERE file_size = 5": "idx_media_items_file_size",
        "SELECT id FROM media_items WHERE folder_id = 1 AND canonical_key IN ('a', 'b')":
            "idx_media_items_folder_canonical_key_id",
        """
        SELECT display_path FROM media_items
        WHERE random_key >= 5 AND is_missing = 0 AND file_size > 0
        ORDER BY random_key, id LIMIT 1
        """: "idx_media_items_random_key_id",
    ]
    for (sql, index) in queries {
        let plan = try database.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.hasPrefix("SEARCH") && $0.contains(index) }, "\(plan)")
        #expect(!plan.contains { $0.contains("TEMP B-TREE") })
    }
}

@Test func rebuildingTheItemsKeepsThemAndNeverReusesAnID() throws {
    let queue = try DatabaseQueue()
    try CatalogDatabase.migrator.migrate(queue, upTo: "v7_folder_sort_indexes")
    let indexes = "SELECT name, sql FROM sqlite_master WHERE type = 'index' AND tbl_name = 'media_items' AND sql NOT NULL"
    let before = try queue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET color_label = 'red', is_provisional = 1")
        try insertMediaItem(db, displayName: "b.jpg", displayPath: "Library/b.jpg", canonicalKey: "library/b.jpg")
        try db.execute(sql: "DELETE FROM media_items WHERE id = 2")
        return try Row.fetchAll(db, sql: indexes)
    }

    try CatalogDatabase.migrator.migrate(queue)

    try queue.write { db in
        let item = try #require(try Row.fetchOne(db, sql: "SELECT * FROM media_items"))
        #expect(item["id"] == 1)
        #expect(item["color_label"] == "red")
        #expect(item["is_provisional"] == 1)
        #expect(item["file_size"] == 1_234)
        let after = try Row.fetchAll(db, sql: indexes)
        #expect(before.allSatisfy { after.contains($0) })

        try insertMediaItem(db, displayName: "c.jpg", displayPath: "Library/c.jpg", canonicalKey: "library/c.jpg")
        #expect(db.lastInsertedRowID == 3)
        // The foreign keys must survive as well.
        #expect(throws: DatabaseError.self) {
            try insertMediaItem(db, folderID: 99, displayName: "d.jpg", displayPath: "X/d.jpg", canonicalKey: "x/d.jpg")
        }
    }
}

/// The window reads the pairs whenever it refreshes, so this mustn't read every
/// photo in the library.
@Test func nameConflictsAreFoundThroughAnIndex() throws {
    let database = try makeLibrary()
    let plan = try database.read { db in
        try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + CatalogDatabase.nameConflictsSQL)
            .map { $0["detail"] as String }
    }
    #expect(plan.contains { $0.contains("idx_media_items_other_name") }, "\(plan)")
}

/// SQLite must start at the folder. Starting at the items would read them all.
@Test func newFolderSpellingFindsItsItemsThroughAnIndex() throws {
    let database = try makeLibrary()
    for sql in [CatalogDatabase.pathsBelowSQL, CatalogDatabase.respellItemsSQL] {
        let plan = try database.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: [1])
                .map { $0["detail"] as String }
        }
        #expect(!plan.isEmpty)
        #expect(!plan.contains { $0.hasPrefix("SCAN media_items") || $0.hasPrefix("SCAN folders") }, "\(plan)")
    }
}
