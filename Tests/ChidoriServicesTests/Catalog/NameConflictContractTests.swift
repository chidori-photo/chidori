// Covers the catalog's part of features/indexing/name-conflicts.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding & MediaTestSeeding

private func bytes(_ text: String?) -> [UInt8]? {
    text.map { Array($0.utf8) }
}

/// A catalog with the root folder `Library`.
private struct Library {
    let catalog: any Catalog
    let root: RootFolder

    init(_ kind: CatalogKind) throws {
        switch kind {
        case .fake: catalog = FakeCatalog()
        case .grdb: catalog = try CatalogDatabase(path: ":memory:")
        }
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    @discardableResult
    func folder(
        _ path: String,
        in parentID: Int64,
        otherName: String? = nil,
        _ state: IndexState = .notIndexed
    ) throws -> Folder {
        try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: parentID,
            path: try RelativePath(path),
            otherName: otherName,
            indexState: state
        )
    }

    func draft(
        _ path: String,
        in folderID: Int64,
        size: Int64 = 100,
        key: Int64 = 1,
        otherName: String? = nil
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folderID,
            kind: .photo,
            path: try RelativePath(path),
            randomKey: try #require(RandomKey(key)),
            metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
            fileSize: size,
            modifiedAt: 1_000,
            dateAdded: 5_000 + key,
            otherName: otherName
        )
    }

    func allItems() throws -> [MediaItem] {
        try catalog.folders().flatMap { try catalog.mediaItems(inFolder: $0.id) }
    }
}

@Test(arguments: CatalogKind.allCases)
func newFolderSpellingReachesEverythingBelowIt(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips = try library.folder("Library/Trips", in: library.root.id, .indexing)
    _ = try catalog.markFolderIndexed(folderID: trips.id, checkedAt: 1_234)
    _ = try catalog.setFolderColorLabel(folderID: trips.id, label: .red)
    let year = try library.folder("Library/Trips/2024", in: trips.id)
    // The same name again further down must not be mistaken for the parent.
    let inner = try library.folder("Library/Trips/2024/Trips", in: year.id)
    let gone = try library.folder("Library/Trips/Gone", in: trips.id)
    _ = try catalog.markFolderMissing(folderID: gone.id)
    let sibling = try library.folder("Library/Trips 2", in: library.root.id)

    let places = [trips, year, inner, gone, sibling]
    for (number, folder) in places.enumerated() {
        try catalog.upsertMediaItems((0..<250).map {
            try library.draft(
                "\(folder.path.displayPath)/\($0).jpg",
                in: folder.id,
                key: Int64(number * 250 + $0)
            )
        })
    }
    let some = try catalog.mediaItems(inFolder: inner.id)
    _ = try catalog.setMediaItemColorLabels(ids: some.prefix(3).map(\.id), label: .blue)
    try catalog.markMediaItemsMissing(ids: some.suffix(2).map(\.id))
    let foldersBefore = try catalog.folders()
    let itemsBefore = try library.allItems()

    let renamed = try library.folder("Library/TRIPS", in: library.root.id, .indexing)

    #expect(renamed.id == trips.id)
    #expect(renamed.path.displayPath == "Library/TRIPS")
    let folders = try catalog.folders()
    #expect(folders.map(\.path.displayPath) == [
        "Library", "Library/TRIPS", "Library/TRIPS/2024", "Library/TRIPS/2024/Trips",
        "Library/TRIPS/Gone", "Library/Trips 2",
    ])
    #expect(folders.map(\.path.canonicalKey) == foldersBefore.map(\.path.canonicalKey))
    #expect(folders.map(\.id) == foldersBefore.map(\.id))
    #expect(folders.map(\.indexState) == foldersBefore.map(\.indexState))
    #expect(folders.map(\.lastCheckedAt) == foldersBefore.map(\.lastCheckedAt))
    #expect(folders.map(\.colorLabel) == foldersBefore.map(\.colorLabel))
    #expect(folders.map(\.isMissing) == foldersBefore.map(\.isMissing))

    let items = try library.allItems()
    #expect(items.count == 1_250)
    let names = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.path.displayPath) })
    #expect(zip(items, itemsBefore).allSatisfy { item, before in
        item.id == before.id
            && item.path.displayPath == "\(names[item.folderID] ?? "")/\(before.displayName)"
            && item.path.canonicalKey == before.path.canonicalKey
            && item.randomKey == before.randomKey
            && item.dateAdded == before.dateAdded
            && item.colorLabel == before.colorLabel
            && item.isMissing == before.isMissing
            && item.metadata == before.metadata
    })
}

@Test(arguments: CatalogKind.allCases)
func newUnicodeFormOfAFolderIsStoredExactly(kind: CatalogKind) throws {
    let library = try Library(kind)
    let cafe = try library.folder("Library/Caf\u{00E9}", in: library.root.id)
    try library.catalog.upsertMediaItems([
        library.draft("Library/Caf\u{00E9}/a.jpg", in: cafe.id),
    ])

    let renamed = try library.folder("Library/Cafe\u{0301}", in: library.root.id)

    #expect(renamed.id == cafe.id)
    #expect(bytes(try library.catalog.folder(id: cafe.id)?.path.displayPath)
        == bytes("Library/Cafe\u{0301}"))
    #expect(bytes(try library.catalog.mediaItems(inFolder: cafe.id).first?.path.displayPath)
        == bytes("Library/Cafe\u{0301}/a.jpg"))
}

/// The new spelling must still fit the folder above it, as for a new folder.
@Test(arguments: CatalogKind.allCases)
func newSpellingBelowAnotherParentIsRejected(kind: CatalogKind) throws {
    let library = try Library(kind)
    let trips = try library.folder("Library/Trips", in: library.root.id)
    #expect(throws: CatalogError.invalidFolder) {
        try library.folder("LIBRARY/TRIPS", in: library.root.id)
    }
    #expect(throws: CatalogError.invalidFolder) {
        try library.folder("Library/TRIPS", in: trips.id)
    }
    #expect(try library.catalog.folder(id: trips.id)?.path.displayPath == "Library/Trips")
}

@Test(arguments: CatalogKind.allCases)
func secondNamesAreListedUntilTheyAreGone(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trip = try library.folder("Library/Trip", in: library.root.id, otherName: "trip")
    try catalog.upsertMediaItems([
        library.draft("Library/b.jpg", in: library.root.id, key: 1, otherName: "B.jpg"),
        library.draft("Library/a.jpg", in: library.root.id, key: 2, otherName: "A.jpg"),
        library.draft("Library/c.jpg", in: library.root.id, key: 3),
    ])
    #expect(trip.otherName == "trip")
    #expect(try catalog.folder(id: trip.id)?.otherName == "trip")
    let items = try catalog.mediaItems(inFolder: library.root.id)
    #expect(items.map(\.otherName) == ["B.jpg", "A.jpg", nil])
    #expect(try catalog.nameConflicts() == [
        NameConflict(kind: .file, path: try RelativePath("Library/a.jpg"), otherName: "A.jpg"),
        NameConflict(kind: .file, path: try RelativePath("Library/b.jpg"), otherName: "B.jpg"),
        NameConflict(kind: .folder, path: try RelativePath("Library/Trip"), otherName: "trip"),
    ])
    #expect(try GetIndexCoverage(store: catalog).execute().nameConflicts.count == 3)

    // One is fixed on the NAS, another is deleted there.
    try catalog.upsertMediaItems([library.draft("Library/a.jpg", in: library.root.id)])
    try catalog.markMediaItemsMissing(ids: [try #require(items.first?.id)])
    #expect(try catalog.nameConflicts().map(\.kind) == [.folder])
    #expect(try catalog.mediaItems(inFolder: library.root.id).allSatisfy { $0.otherName == nil })
    try library.folder("Library/Trip", in: library.root.id)
    #expect(try catalog.nameConflicts().isEmpty)
}

@Test(arguments: CatalogKind.allCases)
func pairsInAMissingFolderAreNotListed(kind: CatalogKind) throws {
    let library = try Library(kind)
    let trip = try library.folder("Library/Trip", in: library.root.id, otherName: "trip")
    #expect(try library.catalog.nameConflicts().count == 1)
    _ = try library.catalog.markFolderMissing(folderID: trip.id)
    #expect(try library.catalog.nameConflicts().isEmpty)
}

@Test(arguments: CatalogKind.allCases, [Int64(100), 200])
func fileInANewSpellingKeepsItsIdentity(kind: CatalogKind, newSize: Int64) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rootID = library.root.id
    try catalog.upsertMediaItems([library.draft("Library/IMG.JPG", in: rootID, key: 7)])
    let hash = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    try catalog.setContentFingerprint(
        folderID: rootID, canonicalKey: "library/img.jpg", fingerprint: hash
    )
    let id = try #require(try catalog.mediaItems(inFolder: rootID).first?.id)
    _ = try catalog.setMediaItemColorLabels(ids: [id], label: .green)

    try catalog.upsertMediaItems([
        library.draft("Library/img.jpg", in: rootID, size: newSize, key: 99, otherName: "Img.jpg"),
    ])

    let items = try catalog.mediaItems(inFolder: rootID)
    #expect(items.map(\.id) == [id])
    let item = try #require(items.first)
    #expect(item.path.displayPath == "Library/img.jpg")
    #expect(item.otherName == "Img.jpg")
    #expect(item.randomKey == RandomKey(7))
    #expect(item.dateAdded == 5_007)
    #expect(item.colorLabel == .green)
    #expect(item.fileSize == newSize)
    #expect(item.contentFingerprint == (newSize == 100 ? hash : nil))
}

@Test(arguments: CatalogKind.allCases)
func missingFileComesBackInItsNewSpelling(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rootID = library.root.id
    try catalog.upsertMediaItems([library.draft("Library/IMG.JPG", in: rootID)])
    let id = try #require(try catalog.mediaItems(inFolder: rootID).first?.id)
    try catalog.markMediaItemsMissing(ids: [id])

    try catalog.upsertMediaItems([library.draft("Library/img.jpg", in: rootID)])

    let items = try catalog.mediaItems(inFolder: rootID)
    #expect(items.map(\.id) == [id])
    #expect(items.map(\.isMissing) == [false])
    #expect(items.map(\.path.displayPath) == ["Library/img.jpg"])
}

/// An adopted item takes the names of the file it now stands for.
@Test(arguments: CatalogKind.allCases)
func adoptedItemTakesOverTheSecondName(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rootID = library.root.id
    try catalog.upsertMediaItems([
        library.draft("Library/old.jpg", in: rootID, otherName: "OLD.jpg"),
    ])
    let old = try #require(try catalog.mediaItems(inFolder: rootID).first)
    let moved = try MediaItem(
        id: old.id,
        volumeID: old.volumeID,
        folderID: old.folderID,
        kind: old.kind,
        path: try RelativePath("Library/new.jpg"),
        randomKey: old.randomKey,
        metadata: old.metadata,
        fileSize: old.fileSize,
        modifiedAt: old.modifiedAt,
        dateAdded: old.dateAdded,
        contentFingerprint: nil,
        otherName: "NEW.jpg"
    )
    _ = try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [old.id],
        adoptions: [RenameMoveAdoption(item: moved)]
    )
    #expect(try catalog.nameConflicts() == [
        NameConflict(kind: .file, path: moved.path, otherName: "NEW.jpg"),
    ])
}
