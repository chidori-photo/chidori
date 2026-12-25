// Covers collection folders in features/collections/smart-collections.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

/// Folders: 1 Trips > 2 Europe > 3 Italy, and 4 Work. Collections: 1 Rome in Europe, 2 Red at
/// the top.
private func makeCatalog() throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    for (name, parentID) in [("Trips", nil), ("Europe", 1), ("Italy", 2), ("Work", nil)] as [(String, Int64?)] {
        _ = try catalog.createCollectionFolder(named: CollectionName(name), inFolder: parentID)
    }
    for (name, folderID) in [("Rome", 2), ("Red", nil)] as [(String, Int64?)] {
        _ = try catalog.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(.label(.red)), inFolder: folderID)
    }
    return catalog
}

/// The domain checks all of this first. SQLite does it again, in case of a mistake.
@Test(arguments: [
    // Inside itself: directly, and through others.
    "UPDATE collection_folders SET parent_id = 1 WHERE id = 1",
    "UPDATE collection_folders SET parent_id = 2 WHERE id = 1",
    "UPDATE collection_folders SET parent_id = 3 WHERE id = 1",
    "INSERT INTO collection_folders (id, parent_id, name, canonical_name) VALUES (9, 9, 'New', 'new')",
    // One name twice, in a folder and at the top: two folders, two collections, and one of each.
    "INSERT INTO collection_folders (parent_id, name, canonical_name) VALUES (2, 'ITALY', 'italy')",
    "INSERT INTO collection_folders (name, canonical_name) VALUES ('WORK', 'work')",
    "INSERT INTO collection_folders (parent_id, name, canonical_name) VALUES (2, 'ROME', 'rome')",
    "INSERT INTO collection_folders (name, canonical_name) VALUES ('RED', 'red')",
    "INSERT INTO smart_collections (folder_id, name, canonical_name, rules) VALUES (2, 'ROME', 'rome', '{}')",
    "INSERT INTO smart_collections (name, canonical_name, rules) VALUES ('RED', 'red', '{}')",
    "INSERT INTO smart_collections (folder_id, name, canonical_name, rules) VALUES (2, 'ITALY', 'italy', '{}')",
    "INSERT INTO smart_collections (name, canonical_name, rules) VALUES ('WORK', 'work', '{}')",
    "UPDATE collection_folders SET canonical_name = 'rome' WHERE id = 3",
    "UPDATE collection_folders SET parent_id = NULL, canonical_name = 'red' WHERE id = 3",
    "UPDATE smart_collections SET canonical_name = 'italy' WHERE id = 1",
    "UPDATE smart_collections SET folder_id = NULL, canonical_name = 'work' WHERE id = 1",
    // No name, or in a folder that isn't there.
    "INSERT INTO collection_folders (name, canonical_name) VALUES ('', 'new')",
    "UPDATE collection_folders SET canonical_name = '' WHERE id = 1",
    "UPDATE smart_collections SET canonical_name = '' WHERE id = 1",
    "UPDATE collection_folders SET parent_id = 99 WHERE id = 1",
    "UPDATE smart_collections SET folder_id = 99 WHERE id = 1",
    // Not empty: with a folder in it, and with a collection.
    "DELETE FROM smart_collections; DELETE FROM collection_folders WHERE id = 2",
    "DELETE FROM collection_folders WHERE id = 3; DELETE FROM collection_folders WHERE id = 2",
])
func theCatalogRefusesWhatWouldDamageCollectionFolders(sql: String) throws {
    let catalog = try makeCatalog()
    let before = try catalog.collectionTree()
    let error = #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: sql) } }
    #expect(error?.resultCode == .SQLITE_CONSTRAINT)
    #expect(try catalog.collectionTree() == before)
}

/// As for a collection, something else wrote it, or another version of Unicode cleans it
/// differently.
@Test func aFolderNameThatCannotBeReadHidesNothing() throws {
    let catalog = try makeCatalog()
    try catalog.write { try $0.execute(sql: "UPDATE collection_folders SET name = 'Trips ' WHERE id = 1") }
    #expect(try catalog.collectionTree().folders.map(\.name?.text) == [nil, "Work", "Europe", "Italy"])
    #expect(try catalog.collectionTree().collections.map(\.name?.text) == ["Rome", "Red"])
    try catalog.moveCollectionFolder(1, toFolder: 4)
    try catalog.renameCollectionFolder(1, to: CollectionName("Trips"))
    #expect(try catalog.collectionTree().folder(id: 1).name?.text == "Trips")
}

/// Without its trigger, a catalog can have a loop. Reading it ends with an error, and the
/// collections can still be listed.
@Test func foldersInsideEachOtherInADamagedCatalogAreAnError() throws {
    let catalog = try makeCatalog()
    try catalog.write { db in
        try db.execute(sql: """
            DROP TRIGGER prevent_collection_folder_loop;
            UPDATE collection_folders SET parent_id = 3 WHERE id = 1;
            """)
    }
    #expect(throws: CatalogError.invalidCollectionTree) { try catalog.collectionTree() }
    #expect(try catalog.smartCollections().count == 2)
}
