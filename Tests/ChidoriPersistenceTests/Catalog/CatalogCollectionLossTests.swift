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

private extension CatalogDatabase {
    /// For collections that were all there before the first rename.
    func collectionLosses(of changes: [FolderPathChange]) async throws -> CollectionLosses {
        try await collectionLosses(of: [FolderRenames(newestCollectionID: .max, changes: changes)])
    }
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

/// "Rome 2019" (2), "Day" (3) inside it and "Cam" (4) inside that, with this many photos each.
private func makeNestedLibrary(_ photos: [Int64]) throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (2, 1, 1, 'Rome 2019', 'Library/Rome 2019', 'library/rome 2019', 'indexed'),
                (3, 1, 2, 'Day', 'Library/Rome 2019/Day', 'library/rome 2019/day', 'indexed'),
                (4, 1, 3, 'Cam', 'Library/Rome 2019/Day/Cam', 'library/rome 2019/day/cam', 'indexed')
            """)
        for (folderID, count) in zip(Int64(2)..., photos) {
            for number in 0..<count {
                let name = "\(folderID)-\(number).jpg"
                try insertMediaItem(db, folderID: folderID, displayName: name, canonicalName: name)
            }
        }
    }
    return catalog
}

/// Each new name is counted with those of the folders above it in place, so that no folder gets what another one's
/// new name did.
@Test func eachNewNameIsCountedWithTheNewNamesAboveItInPlace() async throws {
    let catalog = try makeNestedLibrary([0, 3])
    try save(catalog, "Rome", path("rome"))
    try save(catalog, "Days", path("day"))

    let losses = try await catalog.collectionLosses(of: [
        change(3, "Rome 2019/Day", "Italy 2019/Tag"), change(2, "Rome 2019", "Italy 2019"),
    ])

    #expect(named(losses) == ["Days": 3, "Rome": 3])
    #expect(losses.folderIDs == [2, 3])
    // "Day" has nothing to do with it.
    try catalog.write { try $0.execute(sql: "DELETE FROM smart_collections WHERE name = 'Days'") }
    let rome = try await catalog.collectionLosses(of: [
        change(3, "Rome 2019/Day", "Italy 2019/Tag"), change(2, "Rome 2019", "Italy 2019"),
    ])
    #expect(named(rome) == ["Rome": 3])
    #expect(rome.folderIDs == [2])
}

private let threeNewNames = [
    ("Rome 2019/Day/Cam", "Italy 2019/Tag/Foto"), ("Rome 2019", "Italy 2019"), ("Rome 2019/Day", "Italy 2019/Tag"),
]

private func threeChanges() throws -> [FolderPathChange] {
    try zip([Int64(4), 2, 3], threeNewNames).map { try change($0, $1.0, $1.1) }
}

@Test(arguments: [
    ("rome", Int64(2), 3), ("day", 3, 2), ("cam", 4, 1),
    // In a folder's path only between two of the new names.
    ("italy 2019/day/", nil, 0),
])
func aNewNameIsTheReasonOnlyForWhatItChanges(text: String, folderID: Int64?, count: Int) async throws {
    let catalog = try makeNestedLibrary([1, 1, 1])
    try save(catalog, "Found", path(text))

    let losses = try await catalog.collectionLosses(of: threeChanges())

    #expect(named(losses) == (count == 0 ? [:] : ["Found": count]))
    #expect(losses.folderIDs == Set([folderID].compactMap(\.self)))
}

/// The new name of "Day" gives back some of what the one above took.
@Test func aFolderAboveCanLoseWhileOneInsideItGains() async throws {
    let catalog = try makeNestedLibrary([1, 1, 1])
    try save(catalog, "Rome or Tag", .any([path("rome"), path("tag")]))

    let losses = try await catalog.collectionLosses(of: threeChanges())

    #expect(named(losses) == ["Rome or Tag": 1])
    #expect(losses.folderIDs == [2])
}

/// "Made between" is there for the second new name only, and "Made later" for none.
@Test func aCollectionIsCountedOnlyWithTheNamesThatCameAfterItWasMade() async throws {
    let catalog = try makeLibrary()
    let before = try save(catalog, "Made before", .any([path("rome"), path("other")]))
    let between = try save(catalog, "Made between", .any([path("rome"), path("other")]))
    try save(catalog, "Made later", .any([path("rome"), path("other")]))
    let renames = [FolderRenames]()
        .adding([try change(2, "Rome 2019", "Italy 2019")], newestCollectionID: before.id)
        .adding([try change(4, "Other", "Misc")], newestCollectionID: between.id)

    let losses = try await catalog.collectionLosses(of: renames)

    #expect(named(losses) == ["Made before": 4, "Made between": 1])
    #expect(losses.folderIDs == [2, 4])
}

/// What a collection uses twice is worked out once, in a step of the query before the one that counts, which has
/// to pass on what the count looks at.
@Test func aCollectionThatUsesAnotherTwiceIsCounted() async throws {
    let catalog = try makeLibrary()
    let rome = try save(catalog, "Rome", path("rome"))
    try save(catalog, "Twice", .any([
        .all([.collection(rome.id), .kind(.photo)]), .all([.collection(rome.id), .kind(.video)]),
    ]))

    let losses = try await catalog.collectionLosses(of: [change(2, "Rome 2019", "Italy 2019")])

    #expect(named(losses) == ["Rome": 3, "Twice": 3])
}
