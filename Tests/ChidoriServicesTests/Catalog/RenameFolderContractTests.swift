// Covers how the catalog gives a folder that was renamed outside chidori its new name (#643).
import GRDB
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// - Trip: `a.jpg`, red, and `plain.jpg`
/// - Trip/Day: `b.jpg` with four stars
/// - Trip/Day/Trip: `c.jpg` with the keyword Rome
/// - Trip/Gone, a missing folder with a label: `d.jpg`, green
/// - Trip 2, next to it, and Trip 2/Day: `e.jpg`, blue
///
/// "Trip" stands for the name that a test chooses. All have a fingerprint, and all folders a stored time.
private struct Library {
    let catalog: CatalogDatabase
    let name: String
    private(set) var trip: Int64 = 0
    /// The item of `d.jpg`, which is missing with its folder.
    private(set) var missingID: Int64 = 0
    private(set) var folderIDs: [String: Int64] = [:]

    init(_ name: String = "Trip") throws {
        self.name = name
        catalog = try CatalogDatabase(path: contractCatalogPath())
        folderIDs["Library"] = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library"))).id
        for (parent, child) in [
            ("", name), ("/\(name)", "Day"), ("/\(name)/Day", name), ("/\(name)", "Gone"), ("", "\(name) 2"),
            ("/\(name) 2", "Day"),
        ] {
            let path = "Library\(parent)/\(child)"
            folderIDs[path] = try catalog.seedFolder(
                parentID: folderIDs["Library\(parent)"], path: path, indexState: .indexed).id
        }
        trip = try #require(folderIDs["Library/\(name)"])
        for (number, path) in [
            "\(name)/a", "\(name)/plain", "\(name)/Day/b", "\(name)/Day/\(name)/c", "\(name)/Gone/d", "\(name) 2/Day/e",
        ].enumerated() {
            try add("Library/\(path).jpg", number: number)
        }
        for (name, label) in [("a", Label.red), ("d", .green), ("e", .blue)] {
            _ = try catalog.setMediaItemColorLabels([item(name)], label: label)
        }
        _ = try catalog.setMediaItemRatings([item("b")], rating: .stars(.four))
        try give("Rome", to: "c")
        let gone = try #require(folderIDs["Library/\(name)/Gone"])
        _ = try catalog.setFolderColorLabel(folderID: gone, label: .purple)
        _ = try catalog.markFolderMissing(folderID: gone)
        missingID = try item("d").id
        _ = try catalog.setFolderColorLabel(folderID: trip, label: .yellow)
        try change("UPDATE folders SET listed_modified_at = 5 WHERE index_state = 'indexed'")
    }

    private func add(_ path: String, number: Int) throws {
        let folder = try #require(folderIDs[path.split(separator: "/").dropLast().joined(separator: "/")])
        let size = 100 + Int64(number)
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: 1, folderID: folder, kind: .photo, path: RelativePath(path), metadata: .photo(PhotoMetadata()),
            fileSize: size, modifiedAt: 1_000 * size, dateAdded: size,
            contentFingerprint: ContentFingerprint(fileSize: size, sha256: String(repeating: "\(number)", count: 64)))])
    }

    func change(_ sql: String) throws { try catalog.write { try $0.execute(sql: sql) } }

    func items() throws -> [MediaItem] {
        try catalog.folders().flatMap { try catalog.mediaItems(inFolder: $0.id) }.sorted { $0.id < $1.id }
    }

    /// The item that is called so, apart from ".jpg".
    func item(_ name: String) throws -> MediaItem {
        try #require(try items().first { $0.displayName == name + ".jpg" })
    }

    func give(_ keyword: String, to name: String) throws {
        _ = try PhotoKeywords(catalog: catalog, writer: catalog).add(typed: keyword, to: [item(name)])
    }

    /// As if the files of these photos had been read in the new place.
    func compared(_ names: String...) throws -> [Int64: ComparedPhoto] {
        Dictionary(uniqueKeysWithValues: try names.map { name in
            let item = try item(name)
            return (item.id, ComparedPhoto(
                modifiedAt: item.modifiedAt, fingerprint: try #require(item.contentFingerprint)))
        })
    }

    /// - Parameter absent: If it is nil, `d.jpg`, as if the new place didn't have the folder Gone.
    func rename(
        from old: String? = nil, to new: String, compared: [Int64: ComparedPhoto]? = nil, absent: Set<Int64>? = nil
    ) throws -> FolderRename {
        try catalog.renameFolder(
            trip, from: RelativePath("Library/\(old ?? name)"), to: RelativePath("Library/\(new)"),
            compared: compared ?? self.compared("a", "b", "c"), absent: absent ?? [missingID])
    }

    /// Everything that the catalog has about folders and items.
    func rows() throws -> [Row] {
        try catalog.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM folders ORDER BY id")
                + Row.fetchAll(db, sql: "SELECT * FROM media_items ORDER BY id")
        }
    }
}

/// Unlike `==`, tells Unicode forms apart.
private func scalars(_ path: RelativePath) -> [[Unicode.Scalar]] {
    [Array(path.displayPath.unicodeScalars), Array(path.canonicalKey.unicodeScalars)]
}

@Test(arguments: [
    ("Trip", "Trip to Rome"), ("Trip to Rome", "Trip"), ("100%_a", "100%_a%"), ("Straße", "Große Straße"),
    ("Cafe\u{301}", "Cafe\u{301} e\u{301}"), ("👩‍👩‍👧 Trip", "🏝️"), ("🏝️", "👩‍👩‍👧 Trip"), ("a'b\"c", "?1"),
])
func aFolderGetsItsNewNameWithEverythingInIt(from old: String, to new: String) async throws {
    let library = try Library(old)
    let catalog = library.catalog
    let (folders, items, counts) = (try catalog.folders(), try library.items(), try await catalog.photoCounts())
    let (oldPath, newPath) = (try RelativePath("Library/\(old)"), try RelativePath("Library/\(new)"))
    func moved(_ path: RelativePath) throws -> RelativePath {
        guard path == oldPath || path.isInside(oldPath) else { return path }
        let rest = path.displayPath.unicodeScalars.dropFirst(oldPath.displayPath.unicodeScalars.count)
        return try RelativePath(newPath.displayPath + String(rest))
    }

    let result = try library.rename(to: new)

    let changedIDs = Set(folders.filter { $0.path == oldPath || $0.path.isInside(oldPath) }.map(\.id))
    #expect(changedIDs.count == 4)
    #expect(result == .renamed(folderIDs: changedIDs, newestCollectionID: 0))
    let expected = try folders.map { folder in
        try Folder(
            id: folder.id, volumeID: folder.volumeID, parentID: folder.parentID, path: moved(folder.path),
            indexState: folder.indexState, colorLabel: folder.colorLabel, lastCheckedAt: folder.lastCheckedAt,
            // The next check has to list them.
            listedModifiedAt: changedIDs.contains(folder.id) ? nil : folder.listedModifiedAt,
            failure: folder.failure, isMissing: folder.isMissing, otherName: folder.otherName,
            isChosen: folder.isChosen, subfoldersKnown: folder.subfoldersKnown)
    }
    let found = try catalog.folders()
    #expect(found == expected)
    #expect(found.map(\.path).map(scalars) == expected.map(\.path).map(scalars))
    #expect(try library.items() == items.map { try $0.copy(path: moved($0.path)) })
    #expect(try await catalog.photoCounts() == counts)
}

@Test func aNewNameHasNoSecondSpellingYet() throws {
    let library = try Library()
    _ = try library.catalog.upsertFolder(
        volumeID: 1, parentID: 1, path: RelativePath("Library/Trip"), otherName: "TRIP", foundBy: .other)
    _ = try library.rename(to: "Rome")
    #expect(try library.catalog.read {
        try Int.fetchOne($0, sql: "SELECT count(*) FROM folders WHERE other_name IS NOT NULL")
    } == 0)
}

@Test func aSmartCollectionFindsTheSamePhotosInARenamedFolder() async throws {
    let library = try Library()
    let collection = try library.catalog.createSmartCollection(
        named: CollectionName("Of the trip"), rules: RuleTree(.folder(library.trip, includesSubfolders: true)))
    let before = try await library.catalog.itemIDs(inSmartCollection: collection.id)
    #expect(before.count == 5)
    _ = try library.rename(to: "Rome")
    #expect(try await library.catalog.itemIDs(inSmartCollection: collection.id) == before)
}

/// The user can bring a deleted collection back, with its ID. It found photos by the old name.
@Test func aNewNameComesWithTheNewestCollectionOfThatMoment() throws {
    let library = try Library()
    func make(_ name: String) throws -> Int64 {
        try library.catalog.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(.pathContains(try #require(PathText("Trip"))))).id
    }
    _ = try make("First")
    let deleted = try make("Second")
    try library.change("DELETE FROM smart_collections WHERE id = \(deleted)")

    guard case .renamed(_, let newest) = try library.rename(to: "Rome") else {
        Issue.record("All photos were compared.")
        return
    }

    #expect(newest == deleted)
    #expect(try make("Third") > newest)
}

@Test(arguments: [
    // A folder has the new name, also in another spelling.
    "INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key) VALUES (1, 1, 'ROME', 'Library/ROME', 'library/rome')",
    """
    INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, is_missing)
    VALUES (1, 1, 'Rome', 'Library/Rome', 'library/rome', 1)
    """,
    // The folder is missing, or has another name by now, or another spelling.
    """
    DROP TRIGGER prevent_missing_folder_with_present_contents;
    UPDATE folders SET index_state = 'stale', listed_modified_at = NULL, is_missing = 1 WHERE display_path = 'Library/Trip'
    """,
    "UPDATE folders SET display_name = 'Tour', display_path = 'Library/Tour', canonical_key = 'library/tour' WHERE display_path = 'Library/Trip'",
    "UPDATE folders SET display_name = 'TRIP', display_path = 'Library/TRIP' WHERE display_path = 'Library/Trip'",
])
func aFolderKeepsItsNameIfTheCatalogHasChangedSince(change: String) throws {
    let library = try Library()
    let compared = try library.compared("a", "b", "c")
    try library.change(change)
    let before = try library.rows()
    #expect(try library.rename(to: "Rome", compared: compared) == .refused)
    #expect(try library.rows() == before)
}

@Test func aFolderThatTheCatalogDoesNotHaveIsRefused() throws {
    let library = try Library()
    #expect(try library.catalog.renameFolder(
        99, from: RelativePath("Library/Trip"), to: RelativePath("Library/Rome"), compared: [:], absent: []
    ) == .refused)
}

@Test func onlyTheNameOfAFolderCanChange() throws {
    let library = try Library()
    let before = try library.rows()
    for new in ["Trip 2/Trip", "TRIP", "Trip", "Trip/Rome"] {
        #expect(throws: CatalogError.invalidFolder, "\(new)") { try library.rename(to: new) }
    }
    #expect(throws: CatalogError.invalidFolder) {
        try library.catalog.renameFolder(
            1, from: RelativePath("Library"), to: RelativePath("Photos"), compared: [:], absent: [])
    }
    #expect(try library.rows() == before)
}

@Test(arguments: [
    // No command can cause these: a folder whose path isn't inside that of its parent, or has a NUL, where
    // SQLite would cut it off; folders that contain each other; and a folder in a missing one.
    ("UPDATE folders SET display_path = 'Elsewhere/Day' WHERE display_path = 'Library/Trip/Day'", false),
    ("UPDATE folders SET canonical_key = 'library/tri/day' WHERE display_path = 'Library/Trip/Day'", false),
    ("UPDATE folders SET display_path = 'Library/Trip/Da' || char(0) || 'y' WHERE display_path = 'Library/Trip/Day'", false),
    ("UPDATE folders SET canonical_key = 'library/trip/da' || char(0) || 'y' WHERE display_path = 'Library/Trip/Day'", false),
    ("UPDATE folders SET parent_id = (SELECT id FROM folders WHERE display_path = 'Library/Trip/Day') WHERE display_path = 'Library/Trip'", false),
    ("DROP TRIGGER prevent_present_folder_in_missing_folder_update; UPDATE folders SET parent_id = (SELECT id FROM folders WHERE display_path = 'Library/Trip/Gone'), display_path = 'Library/Trip/Gone/Trip', canonical_key = 'library/trip/gone/trip' WHERE display_path = 'Library/Trip'", true),
])
func damagedFoldersKeepTheirPaths(damage: String, isInMissingFolder: Bool) throws {
    let library = try Library()
    let compared = try library.compared("a", "b", "c")
    try library.change(damage)
    let before = try library.rows()
    #expect(throws: CatalogError.self) {
        try isInMissingFolder
            ? library.rename(from: "Trip/Gone/Trip", to: "Trip/Gone/Rome", compared: compared)
            : library.rename(to: "Rome", compared: compared)
    }
    #expect(try library.rows() == before)
}

/// The folder above is also in the one that gets the name, so the look at the folder above finds nothing wrong.
@Test func aSearchInFoldersThatContainEachOtherEnds() throws {
    let library = try Library()
    let day = try #require(library.folderIDs["Library/Trip/Day"])
    let compared = try library.compared("a", "b", "c")
    try library.change("UPDATE folders SET parent_id = \(day) WHERE id = \(library.trip)")
    let before = try library.rows()
    // SQLite gives up after a million steps, far more than these few folders need. Otherwise a search
    // without an end would hold up the tests and not fail.
    try library.catalog.write { sqlite3_progress_handler($0.sqliteConnection, 1_000_000, { _ in 1 }, nil) }
    #expect(throws: CatalogError.invalidStoredData) {
        try library.catalog.renameFolder(
            day, from: RelativePath("Library/Trip/Day"), to: RelativePath("Library/Trip/Night"),
            compared: compared, absent: [library.missingID])
    }
    #expect(try library.rows() == before)
}

// MARK: - Annotated photos

@Test(arguments: ["a", "b", "c"])
func aPhotoThatWasNotComparedKeepsTheOldName(missing name: String) throws {
    let library = try Library()
    var compared = try library.compared("a", "b", "c")
    compared[try library.item(name).id] = nil
    let before = try library.rows()
    #expect(try library.rename(to: "Rome", compared: compared) == .unproven(itemIDs: [library.item(name).id]))
    #expect(try library.rows() == before)
}

/// The user gives it something while the others are compared.
@Test(arguments: [0, 1, 2])
func aPhotoThatJustGotItsFirstMarkIsComparedToo(mark: Int) throws {
    let library = try Library()
    let plain = try library.item("plain")
    switch mark {
    case 0: _ = try library.catalog.setMediaItemColorLabels([plain], label: .red)
    case 1: _ = try library.catalog.setMediaItemRatings([plain], rating: .rejected)
    default: try library.give("Rome", to: "plain")
    }
    #expect(try library.rename(to: "Rome") == .unproven(itemIDs: [plain.id]))
    let all = try library.compared("a", "b", "c", "plain")
    guard case .renamed = try library.rename(to: "Rome", compared: all) else {
        Issue.record("All of them were compared.")
        return
    }
}

/// Its old place is gone, so it can go missing while others are read. It had no label then, so nobody has read it.
@Test func aPhotoThatWentMissingAfterComparingIsComparedToo() throws {
    let library = try Library()
    let plain = try library.item("plain")
    try library.catalog.markMediaItemsMissing(ids: [plain.id])
    _ = try library.catalog.setMediaItemColorLabels([plain], label: .red)
    let before = try library.rows()
    #expect(try library.rename(to: "Rome") == .unproven(itemIDs: [plain.id]))
    #expect(try library.rows() == before)
}

@Test(arguments: [
    "file_size = 999", "modified_at = modified_at + 1000", "modified_at = modified_at - 1",
    "quick_hash = zeroblob(32)",
])
func aPhotoThatStandsForAnotherFileByNowIsComparedAgain(change: String) throws {
    let library = try Library()
    let compared = try library.compared("a", "b", "c")
    let id = try library.item("b").id
    try library.change("UPDATE media_items SET \(change) WHERE id = \(id)")
    let before = try library.rows()
    #expect(try library.rename(to: "Rome", compared: compared) == .unproven(itemIDs: [id]))
    #expect(try library.rows() == before)
}

/// Not every way to copy a file keeps the rest of the second.
@Test func onlyWholeSecondsOfAFileCount() throws {
    let library = try Library()
    let compared = try library.compared("a", "b", "c").mapValues {
        ComparedPhoto(modifiedAt: $0.modifiedAt + 999, fingerprint: $0.fingerprint)
    }
    guard case .renamed = try library.rename(to: "Rome", compared: compared) else {
        Issue.record("They are the same files.")
        return
    }
}

/// Only a missing one whose file the new place didn't have may be left out.
@Test func aMissingPhotoWhoseFileIsThereIsComparedToo() throws {
    let library = try Library()
    let wasThere = try library.item("a").id
    try library.catalog.markMediaItemsMissing(ids: [wasThere])
    let others = try library.compared("b", "c")
    #expect(try library.rename(to: "Rome", compared: others, absent: [])
        == .unproven(itemIDs: [library.missingID, wasThere].sorted()))
    // They stay missing until a listing shows their files.
    guard case .renamed = try library.rename(
        to: "Rome", compared: library.compared("a", "b", "c", "d"), absent: []) else {
        Issue.record("All of them were compared.")
        return
    }
    #expect(try library.item("d").isMissing && library.item("a").isMissing)
}

/// Another look found its file in the meantime.
@Test func aPhotoThatIsNoLongerMissingIsComparedToo() throws {
    let library = try Library()
    let found = try library.item("b").id
    #expect(try library.rename(to: "Rome", compared: library.compared("a", "c"), absent: [library.missingID, found])
        == .unproven(itemIDs: [found]))
}

/// Nothing can be compared with it, so reading it again and again would never end. That decides it, whatever
/// else is left to read.
@Test func aPhotoWithoutAFingerprintCanNeverBeProven() throws {
    let library = try Library()
    let compared = try library.compared("a", "b")
    let (b, c) = (try library.item("b").id, try library.item("c").id)
    try library.change("UPDATE media_items SET quick_hash = NULL WHERE id IN (\(b), \(library.missingID))")
    let before = try library.rows()
    #expect(try library.rename(to: "Rome", compared: compared) == .unprovable(itemIDs: [b]))
    #expect(try library.rename(to: "Rome", compared: compared, absent: [])
        == .unprovable(itemIDs: [b, library.missingID].sorted()))
    #expect(try library.rows() == before)
    // Without its stars, it needs none.
    try library.change("UPDATE media_items SET rating = 0 WHERE id = \(b)")
    #expect(try library.rename(to: "Rome", compared: compared) == .unproven(itemIDs: [c]))
}
