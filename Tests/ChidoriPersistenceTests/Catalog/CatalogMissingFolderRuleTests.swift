// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
@testable import ChidoriPersistence

private let presentRefusal = "nothing can be present in a missing folder"
private let missingRefusal = "a folder with something present in it cannot be marked missing"

/// In the root folder: Here (2) with the present item 1, Gone (3), which is missing, and Outer (5)
/// with the present folder Inner (6). Gone has the missing folder Inside (4) and the missing item 2.
private func makeLibrary() throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, is_missing)
            VALUES (2, 1, 1, 'Here', 'Library/Here', 'library/here', 0),
                (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', 1),
                (4, 1, 3, 'Inside', 'Library/Gone/Inside', 'library/gone/inside', 1),
                (5, 1, 1, 'Outer', 'Library/Outer', 'library/outer', 0),
                (6, 1, 5, 'Inner', 'Library/Outer/Inner', 'library/outer/inner', 0)
            """)
        try insertMediaItem(db, folderID: 2, displayName: "1.jpg", canonicalName: "1.jpg")
        try db.execute(sql: """
            INSERT INTO media_items
                (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added, is_missing)
            VALUES (3, 'photo', '2.jpg', '2.jpg', 1, 1, 1, 1)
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

private let insertItem = """
    INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
    VALUES (3, 'photo', '3.jpg', '3.jpg', 1, 1, 1)
    """

private let insertFolder = """
    INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key)
    VALUES (1, 3, 'New', 'Library/Gone/New', 'library/gone/new')
    """

@Test(arguments: [
    (insertItem, presentRefusal),
    (insertItem + " ON CONFLICT (folder_id, canonical_name) WHERE is_missing = 0 DO UPDATE SET file_size = 2", presentRefusal),
    ("UPDATE media_items SET is_missing = 0 WHERE id = 2", presentRefusal),
    ("UPDATE media_items SET folder_id = 3 WHERE id = 1", presentRefusal),
    ("UPDATE media_items SET folder_id = 4, is_missing = 0 WHERE id = 2", presentRefusal),
    (insertFolder, presentRefusal),
    ("UPDATE folders SET is_missing = 0 WHERE id = 4", presentRefusal),
    ("UPDATE folders SET parent_id = 3 WHERE id = 6", presentRefusal),
    // Only a photo is present in Here, and only a folder in Outer.
    ("UPDATE folders SET is_missing = 1 WHERE id = 2", missingRefusal),
    ("UPDATE folders SET is_missing = 1 WHERE id = 5", missingRefusal),
])
func theCatalogRefusesAnythingPresentInAMissingFolder(statement: String, refusal: String) throws {
    let catalog = try makeLibrary()
    let before = try rows(catalog)

    let error = #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: statement) } }

    #expect(error?.message == refusal)
    #expect(try rows(catalog) == before)
}

/// Inserting a folder as missing over itself changes no row, as far as the triggers for updates know.
/// A connection that checks foreign keys refuses it anyway, so this one doesn't.
@Test(arguments: [
    "UPDATE media_items SET folder_id = 2 WHERE id = 2",
    """
    INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key)
    VALUES (1, 2, 'B', 'Library/A/B', 'library/a/b')
    """,
])
func aScriptCannotReplaceAFolderWithAMissingOneWhileSomethingInItIsPresent(content: String) throws {
    try withScriptConnection(checkingForeignKeys: false, prepare: { try $0.execute(sql: content) }) { script in
        func folder() throws -> [String] {
            try script.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM folders WHERE id = 2").map { "\($0)" }
            }
        }
        let before = try folder()

        let error = #expect(throws: DatabaseError.self) {
            try script.write { db in
                try db.execute(sql: """
                    INSERT OR REPLACE INTO folders
                        (id, volume_id, parent_id, display_name, display_path, canonical_key, is_missing)
                    VALUES (2, 1, 1, 'A', 'Library/A', 'library/a', 1)
                    """)
            }
        }

        #expect(error?.message == missingRefusal)
        let after = try folder()
        #expect(after == before)
    }
}

/// What is missing can be anywhere, and everything can be found again from the outside in.
@Test(arguments: [
    """
    INSERT INTO media_items
        (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added, is_missing)
    VALUES (3, 'photo', '3.jpg', '3.jpg', 1, 1, 1, 1)
    """,
    """
    INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, is_missing)
    VALUES (1, 3, 'New', 'Library/Gone/New', 'library/gone/new', 1)
    """,
    "UPDATE media_items SET folder_id = 4 WHERE id = 2",
    "UPDATE media_items SET is_missing = 1, folder_id = 3 WHERE id = 1",
    "UPDATE media_items SET folder_id = 6 WHERE id = 1",
    "UPDATE folders SET parent_id = 3, is_missing = 1 WHERE id = 6",
    "UPDATE folders SET parent_id = 2 WHERE id = 6",
    """
    UPDATE folders SET is_missing = 1 WHERE id = 6;
    UPDATE folders SET is_missing = 1 WHERE id = 5;
    UPDATE media_items SET is_missing = 1 WHERE id = 1;
    UPDATE folders SET is_missing = 1 WHERE id = 2;
    """,
    """
    UPDATE folders SET is_missing = 0 WHERE id = 3;
    UPDATE folders SET is_missing = 0 WHERE id = 4;
    UPDATE media_items SET is_missing = 0 WHERE id = 2;
    """,
])
func theCatalogAcceptsWhatKeepsPresentThingsOutOfMissingFolders(statements: String) throws {
    let catalog = try makeLibrary()
    let before = try rows(catalog)

    try catalog.write { try $0.execute(sql: statements) }

    #expect(try rows(catalog) != before)
}
