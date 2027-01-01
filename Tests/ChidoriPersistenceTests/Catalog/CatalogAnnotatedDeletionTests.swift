// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private let itemRefusal = "a photo with a label, rating or keywords cannot be deleted"
private let folderRefusal = "a folder with a color label cannot be deleted"

/// The root folder with items 1 to 3, and the empty folder 2 inside it.
private func makeLibrary() throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for number in 1...3 {
            try insertMediaItem(
                db, displayName: "\(number).jpg", canonicalName: "\(number).jpg",
                quickHash: Data(repeating: 0, count: 32)
            )
        }
        try db.execute(sql: """
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key)
            VALUES (1, 1, 'A', 'Library/A', 'library/a')
            """)
    }
    return catalog
}

/// Every row of the two tables, as text.
private func rows(_ catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        try ["media_items", "folders"].flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY id").map { "\($0)" }
        }
    }
}

/// Item 2 has the label or rating. The others must stay with it, because a statement fails as a whole.
/// Replacing a row deletes it too.
@Test(arguments: [
    "color_label = 'red'", "rating = 1", "rating = 5", "rating = -1", "color_label = 'blue', rating = 3",
    "color_label = 'red', is_missing = 1", "rating = -1, is_missing = 1", "color_label = 'red', is_provisional = 1",
], [
    "DELETE FROM media_items WHERE id = 2",
    "DELETE FROM media_items",
    """
    INSERT OR REPLACE INTO media_items
        (id, folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
    VALUES (2, 1, 'photo', 'new.jpg', 'new.jpg', 1, 1, 1)
    """,
])
func theCatalogRefusesToDeleteAPhotoWithALabelOrRating(annotation: String, deletion: String) throws {
    let catalog = try makeLibrary()
    try catalog.write { try $0.execute(sql: "UPDATE media_items SET \(annotation) WHERE id = 2") }
    let before = try rows(catalog)

    let error = #expect(throws: DatabaseError.self) {
        try catalog.write { db in
            // Nothing of the transaction may be left.
            try db.execute(sql: "UPDATE media_items SET display_name = 'x' WHERE id = 1")
            try db.execute(sql: deletion)
        }
    }

    #expect(error?.message == itemRefusal)
    #expect(try rows(catalog) == before)
}

@Test(arguments: ["color_label = 'green'", "color_label = 'green', is_missing = 1"], [
    "DELETE FROM folders WHERE id = 2",
    """
    INSERT OR REPLACE INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key)
    VALUES (2, 1, 1, 'B', 'Library/B', 'library/b')
    """,
])
func theCatalogRefusesToDeleteAFolderWithALabel(annotation: String, deletion: String) throws {
    let catalog = try makeLibrary()
    try catalog.write { try $0.execute(sql: "UPDATE folders SET \(annotation) WHERE id = 2") }
    let before = try rows(catalog)

    let error = #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: deletion) } }

    #expect(error?.message == folderRefusal)
    #expect(try rows(catalog) == before)
}

private func addKeyword(_ db: Database) throws {
    try db.execute(sql: """
        INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (1, NULL, 'Rome', 'rome');
        INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (2, 1);
        """)
}

private func keywordLinks(_ db: Database) throws -> [Int64] {
    try Int64.fetchAll(db, sql: "SELECT item_id FROM media_item_keywords")
}

private let replaceItem2 = """
    INSERT OR REPLACE INTO media_items
        (id, folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
    VALUES (2, 1, 'photo', 'new.jpg', 'new.jpg', 1, 1, 1)
    """

/// Replacing it would give the new photo the keywords, which foreign keys don't mind.
@Test(arguments: ["DELETE FROM media_items WHERE id = 2", replaceItem2])
func theCatalogRefusesToDeleteAPhotoThatHasOnlyKeywords(deletion: String) throws {
    let catalog = try makeLibrary()
    try catalog.write(addKeyword)
    let before = try rows(catalog)

    let error = #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: deletion) } }

    #expect(error?.message == itemRefusal)
    #expect(try rows(catalog) == before)
    #expect(try catalog.read(keywordLinks) == [2])
}

/// A connection to the catalog's file that chidori didn't open, such as one of a script.
func withScriptConnection(
    checkingForeignKeys: Bool = true, prepare: (Database) throws -> Void, _ body: (DatabaseQueue) throws -> Void
) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-script-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let catalog = try CatalogDatabase(path: path)
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, displayName: "1.jpg", canonicalName: "1.jpg")
        try insertMediaItem(db, displayName: "2.jpg", canonicalName: "2.jpg")
        try db.execute(sql: """
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key)
            VALUES (1, 1, 'A', 'Library/A', 'library/a')
            """)
        try prepare(db)
    }
    var configuration = Configuration()
    configuration.foreignKeysEnabled = checkingForeignKeys
    let script = try DatabaseQueue(path: path, configuration: configuration)
    try body(script)
}

@Test func aScriptThatDoesNotCheckForeignKeysCannotDeleteAPhotoWithKeywords() throws {
    try withScriptConnection(checkingForeignKeys: false, prepare: addKeyword) { script in
        let error = #expect(throws: DatabaseError.self) {
            try script.write { try $0.execute(sql: "DELETE FROM media_items WHERE id = 2") }
        }
        #expect(error?.message == itemRefusal)
        let links = try script.read(keywordLinks)
        #expect(links == [2])
    }
}

/// SQLite runs the triggers for a replaced row only with `recursive_triggers`, which each connection
/// turns on for itself. A script that doesn't still replaces a labeled photo or folder. A table and a
/// few more triggers could stop that without stopping an upsert; chidori doesn't have them (#1258).
@Test func aScriptCanReplaceALabeledPhotoOnlyWithoutRecursiveTriggers() throws {
    try withScriptConnection(prepare: { db in
        try db.execute(sql: """
            UPDATE media_items SET color_label = 'red' WHERE id = 2;
            UPDATE folders SET color_label = 'red' WHERE id = 2;
            """)
    }) { script in
        let replaceFolder = """
            INSERT OR REPLACE INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key)
            VALUES (2, 1, 1, 'B', 'Library/B', 'library/b')
            """
        func setRecursiveTriggers(_ on: Bool) throws {
            try script.writeWithoutTransaction { try $0.execute(sql: "PRAGMA recursive_triggers = \(on)") }
        }
        try setRecursiveTriggers(true)
        for (statement, refusal) in [(replaceItem2, itemRefusal), (replaceFolder, folderRefusal)] {
            let error = #expect(throws: DatabaseError.self) { try script.write { try $0.execute(sql: statement) } }
            #expect(error?.message == refusal)
        }
        try setRecursiveTriggers(false)
        // The known gap.
        try script.write { try $0.execute(sql: replaceItem2) }
        let label = try script.read {
            try String.fetchOne($0, sql: "SELECT color_label FROM media_items WHERE id = 2")
        }
        #expect(label == nil)
    }
}

/// Also once the user has taken the label or rating away again.
@Test func whatHasNoLabelOrRatingCanBeDeleted() throws {
    let catalog = try makeLibrary()
    try catalog.write { db in
        try db.execute(sql: """
            UPDATE media_items SET color_label = 'red', rating = 2 WHERE id = 2;
            UPDATE media_items SET color_label = NULL, rating = 0 WHERE id = 2;
            UPDATE folders SET color_label = 'red' WHERE id = 2;
            UPDATE folders SET color_label = NULL WHERE id = 2;
            DELETE FROM media_items;
            DELETE FROM folders WHERE id = 2;
            """)
    }
    #expect(try rows(catalog).count == 1)
}

/// Item 1 went missing, and the new item 3 is the same photo in its new place. Returns the items that
/// the match changed.
private func match(
    in catalog: CatalogDatabase, old: (label: String, rating: Int), new: (label: String, rating: Int)
) throws -> [MediaItem] {
    try catalog.write { db in
        try db.execute(sql: """
            UPDATE media_items SET is_missing = 1, color_label = \(old.label), rating = \(old.rating) WHERE id = 1;
            UPDATE media_items SET is_provisional = 1, color_label = \(new.label), rating = \(new.rating) WHERE id = 3;
            """)
    }
    let missing = try #require(try catalog.mediaItems(ids: [1]).first)
    let moved = try MediaItem(
        id: 1, volumeID: missing.volumeID, folderID: 1, kind: .photo, path: RelativePath("Library/3.jpg"),
        metadata: missing.metadata, fileSize: missing.fileSize, modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded, contentFingerprint: missing.contentFingerprint)
    return try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [], adoptions: [RenameMoveAdoption(item: moved, removeProvisionalID: 3)])
}

/// The match deletes item 3, whose label and rating item 1 has by then. Either can come from either item.
@Test(arguments: [("NULL", 0), ("'red'", 0), ("NULL", 4), ("'red'", 4)], [("NULL", 0), ("'red'", 0), ("NULL", 4), ("'red'", 4)])
func aMovedPhotoKeepsTheLabelAndRatingOfBothPlaces(old: (String, Int), new: (String, Int)) throws {
    let catalog = try makeLibrary()

    let adopted = try match(in: catalog, old: old, new: new)

    #expect(adopted.map(\.id) == [1])
    let items = try catalog.mediaItems(inFolder: 1)
    #expect(items.map(\.id).sorted() == [1, 2])
    let kept = try #require(items.first { $0.id == 1 })
    #expect(kept.displayName == "3.jpg" && !kept.isMissing)
    #expect(kept.colorLabel == ([old.0, new.0].contains("'red'") ? .red : nil))
    #expect(kept.rating == ([old.1, new.1].contains(4) ? .stars(.four) : .unrated))
}

/// Two different labels or ratings are never merged, so there is no match and nothing is deleted.
@Test(arguments: [(("'red'", 0), ("'blue'", 0)), (("'red'", 4), ("'red'", 3)), (("'red'", 4), ("'blue'", 4))])
func aMovedPhotoWithDifferentLabelsOrRatingsStaysTwoItems(old: (String, Int), new: (String, Int)) throws {
    let catalog = try makeLibrary()

    #expect(try match(in: catalog, old: old, new: new).isEmpty)

    let saved = try catalog.read { db in
        try Row.fetchAll(db, sql: """
            SELECT quote(color_label) AS label, rating, is_missing FROM media_items
            WHERE id IN (1, 3) ORDER BY id
            """).map { "\($0["label"] as String) \($0["rating"] as Int) \($0["is_missing"] as Int)" }
    }
    #expect(saved == ["\(old.0) \(old.1) 1", "\(new.0) \(new.1) 0"])
}
