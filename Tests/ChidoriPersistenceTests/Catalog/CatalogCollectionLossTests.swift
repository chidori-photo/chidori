// Covers "Only smart collections that find fewer photos are named" in features/indexing/missing-files-and-folders.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

/// "Rome 2019" (2) with "Day" (3) inside it, and "Other" (4). Folder 2 has two photos that count, one that
/// is missing and one file that chidori doesn't support.
private func makeLibrary() throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (2, 1, 1, 'Rome 2019', 'Library/Rome 2019', 'library/rome 2019', 'indexed'),
                (3, 1, 2, 'Day', 'Library/Rome 2019/Day', 'library/rome 2019/day', 'indexed'),
                (4, 1, 1, 'Other', 'Library/Other', 'library/other', 'indexed')
            """)
        try insertMediaItem(db, folderID: 2, displayName: "a.jpg", canonicalName: "a.jpg")
        try insertMediaItem(db, folderID: 2, displayName: "b.jpg", canonicalName: "b.jpg")
        try insertMediaItem(db, folderID: 2, displayName: "gone.jpg", canonicalName: "gone.jpg")
        try insertMediaItem(db, folderID: 2, kind: "unsupported", displayName: "c.raw", canonicalName: "c.raw")
        try insertMediaItem(db, folderID: 3, displayName: "d.jpg", canonicalName: "d.jpg")
        try insertMediaItem(db, folderID: 4, displayName: "e.jpg", canonicalName: "e.jpg")
        try db.execute(sql: "UPDATE media_items SET is_missing = 1 WHERE display_name = 'gone.jpg'")
    }
    return catalog
}

private func change(_ id: Int64, _ from: String, _ to: String) throws -> FolderPathChange {
    FolderPathChange(folderID: id, from: try RelativePath("Library/" + from), to: try RelativePath("Library/" + to))
}

private func path(_ text: String) throws -> CollectionRule {
    .pathContains(try #require(PathText(text)))
}

@discardableResult
private func save(_ catalog: CatalogDatabase, _ name: String, _ rule: CollectionRule) throws -> CollectionReference {
    let change = try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule))
    return try catalog.smartCollection(id: change.id).reference
}

private func named(_ losses: CollectionLosses) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: losses.collections.map { ($0.reference.name?.text ?? "", $0.count) })
}

/// The same whether the catalog has the old name or the new one already.
@Test(arguments: [false, true])
func onlyCollectionsThatFindFewerPhotosAreNamed(hasNewName: Bool) async throws {
    let catalog = try makeLibrary()
    let rome = try save(catalog, "Rome", path("rome"))
    try save(catalog, "Uses Rome", .all([.collection(rome.id), .kind(.photo)]))
    try save(catalog, "Not Italy", .all([.kind(.photo), .not(path("italy"))]))
    // The text goes from the folder's name into the names inside it.
    try save(catalog, "Into a folder", path("me 2019/day"))
    try save(catalog, "Into a file", path("me 2019/a.j"))
    // These find as many or more.
    try save(catalog, "Not Rome", .not(path("rome")))
    try save(catalog, "Without Rome", .all([.kind(.photo), .not(.collection(rome.id))]))
    try save(catalog, "Rome or Italy", .any([path("rome"), path("italy")]))
    try save(catalog, "Days", path("day"))
    try save(catalog, "Other", path("other"))
    try save(catalog, "Red Rome", .all([path("rome"), .label(.red)]))
    try save(catalog, "Folder", .folder(2, includesSubfolders: true))
    if hasNewName {
        try catalog.write { try $0.execute(sql: """
            UPDATE folders SET display_path = replace(display_path, 'Rome 2019', 'Italy 2019'),
                canonical_key = replace(canonical_key, 'rome 2019', 'italy 2019')
            """) }
    }

    let losses = try await catalog.collectionLosses(of: [change(2, "Rome 2019", "Italy 2019")])

    #expect(named(losses) == [
        "Into a file": 1, "Into a folder": 1, "Not Italy": 3, "Rome": 3, "Uses Rome": 3,
    ])
    #expect(losses.folderIDs == [2])
}

@Test func aRenamedFolderInsideARenamedOneIsCountedWithItsOwnNames() async throws {
    let catalog = try makeLibrary()
    try save(catalog, "Days", path("day"))
    try save(catalog, "Rome", path("rome"))
    try save(catalog, "Tags", path("tag"))

    let losses = try await catalog.collectionLosses(of: [
        change(2, "Rome 2019", "Italy 2019"), change(3, "Rome 2019/Day", "Italy 2019/Tag"),
    ])

    #expect(named(losses) == ["Days": 1, "Rome": 3])
    #expect(losses.folderIDs == [2, 3])
}
