// Covers how the catalog stores missing files and folders in
// features/indexing/missing-files-and-folders.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding & MediaTestSeeding

private struct Library {
    let catalog: any Catalog
    let root: RootFolder

    init(_ catalog: any Catalog) throws {
        self.catalog = catalog
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    init(_ kind: CatalogKind) throws {
        switch kind {
        case .fake: try self.init(FakeCatalog())
        case .grdb: try self.init(try CatalogDatabase(path: ":memory:"))
        }
    }

    func add(_ path: String, in parentID: Int64? = nil, _ state: IndexState = .notIndexed) throws -> Int64 {
        try catalog.seedFolder(parentID: parentID ?? root.id, path: path, indexState: state).id
    }

    /// Registers a folder as a listing of its parent does.
    func find(_ id: Int64, by finder: FolderFinder) throws -> Folder {
        let folder = try folder(id)
        return try catalog.upsertFolder(
            volumeID: folder.volumeID,
            parentID: folder.parentID,
            path: folder.path,
            foundBy: finder
        )
    }

    func folder(_ id: Int64) throws -> Folder {
        try #require(try catalog.folder(id: id))
    }

    func draft(
        _ name: String,
        in folderID: Int64,
        size: Int64 = 100,
        modifiedAt: Int64 = 1_000,
        number: Int64 = 1,
        otherName: String? = nil
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folderID,
            kind: .photo,
            path: try RelativePath(folder(folderID).path.displayPath + "/" + name),
            metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
            fileSize: size,
            modifiedAt: modifiedAt,
            dateAdded: 5_000 + number,
            otherName: otherName
        )
    }

    func items(in folderID: Int64) throws -> [MediaItem] {
        try catalog.mediaItems(inFolder: folderID)
    }
}

@Test(arguments: CatalogKind.allCases)
func missingFolderTakesEverythingInsideAlong(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trip = try library.add("Library/Trip", .indexed)
    let indexed = try library.add("Library/Trip/Indexed", in: trip, .indexed)
    let deep = try library.add("Library/Trip/Indexed/Deep", in: indexed, .indexing)
    let partial = try library.add("Library/Trip/Partial", in: trip, .indexing)
    let failed = try library.add("Library/Trip/Failed", in: trip, .indexing)
    let similar = try library.add("Library/Trip 2", .indexing)
    _ = try catalog.recordFolderFailure(folderID: failed, failure: .timedOut)
    try catalog.upsertMediaItems([
        library.draft("a.jpg", in: trip, number: 1, otherName: "A.jpg"),
        library.draft("b.jpg", in: partial, number: 2),
        library.draft("c.jpg", in: similar, number: 3),
    ])
    let before = try library.items(in: trip) + library.items(in: partial)
    _ = try catalog.setFolderColorLabel(folderID: indexed, label: .green)
    for id in [trip, indexed] {
        let folder = try library.folder(id)
        _ = try catalog.upsertFolder(
            volumeID: folder.volumeID, parentID: folder.parentID, path: folder.path,
            otherName: folder.displayName.uppercased(), foundBy: .other
        )
        #expect(try library.folder(id).otherName != nil)
    }
    _ = try catalog.setMediaItemColorLabels(ids: before.map(\.id), label: .red)

    let gone = try catalog.markFolderMissing(folderID: trip)

    #expect(gone == [trip, indexed, deep, partial, failed])
    for id in gone {
        #expect(try library.folder(id).isMissing)
        // The NAS no longer shows a second name either.
        #expect(try library.folder(id).otherName == nil)
    }
    #expect(try library.folder(trip).indexState == .stale)
    #expect(try library.folder(indexed).indexState == .stale)
    #expect(try library.folder(indexed).colorLabel == .green)
    #expect(try library.folder(deep).indexState == .notIndexed)
    #expect(try library.folder(partial).indexState == .stale)
    #expect(try library.folder(failed).failure == .timedOut)
    #expect(try catalog.failedFolders().isEmpty)
    #expect(try catalog.nameConflicts().isEmpty)
    let after = try library.items(in: trip) + library.items(in: partial)
    #expect(after.allSatisfy { $0.isMissing && $0.colorLabel == .red })
    #expect(after.map(\.id) == before.map(\.id))
    #expect(after.map(\.dateAdded) == before.map(\.dateAdded))
    #expect(try !library.folder(similar).isMissing)
    #expect(try library.folder(similar).indexState == .indexing)
    #expect(try library.items(in: similar).allSatisfy { !$0.isMissing })
    #expect(try catalog.missingFolderIDsWithItems() == [trip, partial])

    // Doing it again changes nothing.
    #expect(try catalog.markFolderMissing(folderID: trip) == gone)
    #expect(try library.items(in: trip) + library.items(in: partial) == after)
}

@Test(arguments: CatalogKind.allCases)
func changesCanBeCheckedForWhileTheOnlyIndexedFolderIsMissing(kind: CatalogKind) throws {
    let library = try Library(kind)
    let coverage = GetIndexCoverage(store: library.catalog)
    #expect(try !coverage.execute().canCheckForChanges)
    let trip = try library.add("Library/Trip", .indexed)
    #expect(try coverage.execute().canCheckForChanges)

    _ = try library.catalog.markFolderMissing(folderID: trip)

    #expect(try coverage.execute().indexedFolderCount == 0)
    #expect(try coverage.execute().canCheckForChanges)
}

@Test(arguments: CatalogKind.allCases)
func rootAndUnknownFoldersCannotGoMissing(kind: CatalogKind) throws {
    let library = try Library(kind)
    let trip = try library.add("Library/Trip", .indexed)
    try library.catalog.upsertMediaItems([library.draft("a.jpg", in: library.root.id)])
    #expect(throws: CatalogError.invalidFolder) {
        _ = try library.catalog.markFolderMissing(folderID: library.root.id)
    }
    #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try library.catalog.markFolderMissing(folderID: 999)
    }
    #expect(try library.folder(trip).indexState == .indexed)
    #expect(try library.items(in: library.root.id).allSatisfy { !$0.isMissing })
}

@Test(arguments: CatalogKind.allCases)
func listedFolderComesBackWithoutWhatIsInside(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trip = try library.add("Library/Trip", .indexed)
    let day = try library.add("Library/Trip/Day", in: trip, .indexed)
    try catalog.upsertMediaItems([library.draft("a.jpg", in: trip)])
    _ = try catalog.markFolderMissing(folderID: trip)

    #expect(try library.find(trip, by: .other).isMissing == false)
    #expect(try !library.folder(trip).isMissing)
    #expect(try library.folder(trip).indexState == .stale)
    #expect(try library.folder(day).isMissing)
    #expect(try library.items(in: trip).allSatisfy(\.isMissing))

    // An index job also indexes it, whatever its state was.
    _ = try catalog.markFolderMissing(folderID: trip)
    #expect(try library.find(trip, by: .indexJob).indexState == .indexing)
    #expect(try library.find(day, by: .indexJob).indexState == .indexing)

    // But not if it failed: that waits until the user retries it.
    let bad = try library.add("Library/Bad", .indexing)
    _ = try catalog.recordFolderFailure(folderID: bad, failure: .permissionDenied)
    _ = try catalog.markFolderMissing(folderID: bad)
    let found = try library.find(bad, by: .indexJob)
    #expect(!found.isMissing)
    #expect(found.indexState == .notIndexed)
    #expect(try catalog.failedFolders().map(\.id) == [bad])
}

@Test(arguments: CatalogKind.allCases)
func missingItemComesBackOnlyForTheSameFile(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rootID = library.root.id
    try catalog.upsertMediaItems([library.draft("a.jpg", in: rootID, number: 1)])
    let old = try #require(try library.items(in: rootID).first)
    let hash = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    try catalog.setContentFingerprint(folderID: rootID, canonicalKey: "library/a.jpg", fingerprint: hash)
    _ = try catalog.setMediaItemColorLabels(ids: [old.id], label: .red)
    try catalog.markMediaItemsMissing(ids: [old.id])

    // Another file took the name.
    try catalog.upsertMediaItems([
        library.draft("a.jpg", in: rootID, size: 200, number: 2, otherName: "A.jpg"),
    ])
    var items = try library.items(in: rootID)
    #expect(items.map(\.isMissing) == [true, false])
    #expect(items.map(\.colorLabel) == [.red, nil])
    #expect(items.map(\.dateAdded) == [5_001, 5_002])

    // An edit of that file doesn't make it a third one.
    try catalog.upsertMediaItems([
        library.draft("a.jpg", in: rootID, size: 300, number: 3, otherName: "A.jpg"),
    ])
    items = try library.items(in: rootID)
    #expect(items.map(\.isMissing) == [true, false])
    #expect(items.map(\.fileSize) == [100, 300])

    // The old file is back. Its time lost the milliseconds.
    try catalog.upsertMediaItems([library.draft("a.jpg", in: rootID, modifiedAt: 1_999, number: 4)])
    items = try library.items(in: rootID)
    #expect(items.map(\.isMissing) == [false])
    #expect(items.map(\.colorLabel) == [.red])
    #expect(items.map(\.dateAdded) == [5_001])
    #expect(items.first?.modifiedAt == 1_999)
    #expect(items.first?.contentFingerprint == hash)
}

/// The new name may belong to a missing item, but not to a present one.
@Test(arguments: CatalogKind.allCases)
func renamedItemCanTakeTheNameOfAMissingOne(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rootID = library.root.id
    try catalog.upsertMediaItems([
        library.draft("old.jpg", in: rootID, number: 1),
        library.draft("taken.jpg", in: rootID, number: 2),
    ])
    let items = try library.items(in: rootID)
    let old = try #require(items.first)
    let renamed = try old.copy(path: RelativePath("Library/taken.jpg"))
    #expect(throws: CatalogError.pathCollision(volumeID: 1, canonicalKey: "library/taken.jpg")) {
        _ = try catalog.applyRenameMoveAdoptions(
            markingMissingIDs: [old.id],
            adoptions: [RenameMoveAdoption(item: renamed)]
        )
    }

    _ = try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: items.map(\.id),
        adoptions: [RenameMoveAdoption(item: renamed)]
    )
    #expect(try library.items(in: rootID).map(\.displayName) == ["taken.jpg", "taken.jpg"])
    #expect(try library.items(in: rootID).map(\.isMissing) == [false, true])
}

@Test(arguments: CatalogKind.allCases)
func folderListHidesMissingFoldersWithNothingToKeep(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let present = try library.add("Library/Present")
    let nothing = try library.add("Library/Nothing", .indexed)
    _ = try library.add("Library/Nothing/Deep", in: nothing, .indexed)
    let labeled = try library.add("Library/Labeled")
    _ = try catalog.setFolderColorLabel(folderID: labeled, label: .red)
    let withItems = try library.add("Library/WithItems", .indexed)
    try catalog.upsertMediaItems([library.draft("a.jpg", in: withItems)])
    // Only something inside these two is worth keeping.
    let outer = try library.add("Library/Outer", .indexed)
    let inner = try library.add("Library/Outer/Inner", in: outer, .indexed)
    _ = try library.add("Library/Outer/Empty", in: outer, .indexed)
    let innermost = try library.add("Library/Outer/Inner/Labeled", in: inner)
    _ = try catalog.setFolderColorLabel(folderID: innermost, label: .blue)
    let folders = GetLibraryFolders(store: catalog)
    #expect(try folders.execute().count == 10)

    for id in [nothing, labeled, withItems, outer] {
        _ = try catalog.markFolderMissing(folderID: id)
    }

    #expect(try folders.execute().map(\.folder.id)
        == [library.root.id, labeled, outer, inner, innermost, present, withItems])
}

@Test(arguments: CatalogKind.allCases)
func missingFoldersCannotBeChosenForIndexing(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trip = try library.add("Library/Trip", .indexed)
    _ = try catalog.markFolderMissing(folderID: trip)
    let volume = try #require(try catalog.volume(id: library.root.volumeID))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)

    // Neither it nor a new folder inside it.
    for path in ["Library/Trip", "Library/Trip/New"] {
        #expect(throws: IndexSubtreeError.folderMissing) {
            _ = try choose.execute([
                FolderLocation(volumeIdentity: volume.identity, relativePath: try RelativePath(path)),
            ])
        }
    }
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(.folders([trip]))
    }
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try catalog.folders().count == 2)
}

/// Expanding a folder that came back must list it again (#158).
@Test func missingFolderForgetsThatItsSubfoldersAreKnown() throws {
    let database = try CatalogDatabase(path: ":memory:")
    let library = try Library(database)
    let trip = try library.add("Library/Trip")
    _ = try library.add("Library/Trip/Day", in: trip)
    try database.write { try $0.execute(sql: "UPDATE folders SET subfolders_known = 1") }
    _ = try database.markFolderMissing(folderID: trip)
    let known = try database.read { db in
        try Int64.fetchAll(db, sql: "SELECT id FROM folders WHERE subfolders_known = 1")
    }
    #expect(known == [library.root.id])
}

/// What someone could try to save as present inside a missing folder.
private enum PresentThing: CaseIterable {
    case newFolder, newFolderOfAJob, returnedFolder, returnedFolderOfAJob, respelledFolder
    case newPhoto, returnedPhoto, changedPhoto
    case adoptedPhoto, photoAdoptedOverANewItem, photoAdoptedAlone
}

/// The missing folder `Trip` with a subfolder and two photos, one of them not compared yet,
/// and next to it a missing photo with a label and a present one.
private struct LibraryWithMissingFolder {
    let library: Library
    let trip, day: Int64
    let provisional, moved: MediaItem

    init(_ kind: CatalogKind) throws {
        library = try Library(kind)
        let catalog = library.catalog
        let rootID = library.root.id
        trip = try library.add("Library/Trip", .indexed)
        day = try library.add("Library/Trip/Day", in: trip, .indexed)
        let new = try library.draft("new.jpg", in: trip, number: 2)
        try catalog.upsertMediaItems([
            library.draft("a.jpg", in: trip, number: 1),
            MediaItemDraft(
                volumeID: new.volumeID, folderID: trip, kind: .photo, path: new.path, metadata: new.metadata,
                fileSize: new.fileSize, modifiedAt: new.modifiedAt, dateAdded: new.dateAdded, isProvisional: true
            ),
            library.draft("moved.jpg", in: rootID, number: 3),
            library.draft("here.jpg", in: rootID, number: 4),
        ])
        provisional = try #require(try library.items(in: trip).first(where: \.isProvisional))
        moved = try #require(try library.items(in: rootID).first { $0.displayName == "moved.jpg" })
        _ = try catalog.setMediaItemColorLabels(ids: [moved.id], label: .red)
        try catalog.markMediaItemsMissing(ids: [moved.id])
        _ = try catalog.markFolderMissing(folderID: trip)
    }

    /// Everything in the catalog, with names in their exact spelling.
    func state() throws -> [String] {
        let folders = try library.catalog.folders()
        return folders.map { "\($0) \($0.path.displayPath)" }
            + (try folders.flatMap { try library.items(in: $0.id) }.map { "\($0) \($0.path.displayPath)" })
    }

    /// Each batch begins with something that could be saved alone.
    func save(_ thing: PresentThing) throws {
        let catalog = library.catalog
        func upsert(_ path: String, otherName: String? = nil, by finder: FolderFinder) throws {
            _ = try catalog.upsertFolder(
                volumeID: library.root.volumeID, parentID: trip, path: RelativePath(path),
                otherName: otherName, foundBy: finder
            )
        }
        func upsert(_ draft: MediaItemDraft) throws {
            try catalog.upsertMediaItems([library.draft("first.jpg", in: library.root.id, number: 8), draft])
        }
        func adopt(as name: String, removing provisionalID: Int64?) throws {
            let here = try #require(try library.items(in: library.root.id).first { $0.displayName == "here.jpg" })
            _ = try catalog.applyRenameMoveAdoptions(markingMissingIDs: [here.id], adoptions: [
                RenameMoveAdoption(item: here.copy(path: RelativePath("Library/renamed.jpg"))),
                RenameMoveAdoption(item: movedItem(as: name), removeProvisionalID: provisionalID),
            ])
        }
        switch thing {
        case .newFolder: try upsert("Library/Trip/New", by: .other)
        case .newFolderOfAJob: try upsert("Library/Trip/New", by: .indexJob)
        case .returnedFolder: try upsert("Library/Trip/Day", by: .other)
        case .returnedFolderOfAJob: try upsert("Library/Trip/Day", by: .indexJob)
        case .respelledFolder: try upsert("Library/Trip/DAY", otherName: "Day", by: .other)
        case .newPhoto: try upsert(library.draft("b.jpg", in: trip, number: 9))
        case .returnedPhoto: try upsert(library.draft("a.jpg", in: trip, number: 9))
        case .changedPhoto: try upsert(library.draft("a.jpg", in: trip, size: 200, number: 9))
        case .adoptedPhoto: try adopt(as: "b.jpg", removing: nil)
        case .photoAdoptedOverANewItem: try adopt(as: "new.jpg", removing: provisional.id)
        case .photoAdoptedAlone: _ = try catalog.adoptMissingMediaItem(movedItem(as: "b.jpg"))
        }
    }

    private func movedItem(as name: String) throws -> MediaItem {
        try MediaItem(
            id: moved.id, volumeID: moved.volumeID, folderID: trip, kind: moved.kind,
            path: RelativePath("Library/Trip/" + name), metadata: moved.metadata, fileSize: moved.fileSize,
            modifiedAt: moved.modifiedAt, dateAdded: moved.dateAdded, contentFingerprint: nil
        )
    }
}

@Test(arguments: CatalogKind.allCases, PresentThing.allCases)
private func nothingIsSavedAsPresentInsideAMissingFolder(kind: CatalogKind, thing: PresentThing) throws {
    let test = try LibraryWithMissingFolder(kind)
    let before = try test.state()

    #expect(throws: CatalogError.folderMissing(test.trip)) { try test.save(thing) }
    #expect(try test.state() == before)

    // The folder has to be found again first.
    _ = try test.library.find(test.trip, by: .other)
    #expect(throws: Never.self) { try test.save(thing) }
    #expect(try test.state() != before)
}
