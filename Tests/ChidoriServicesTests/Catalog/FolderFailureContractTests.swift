// Covers features/indexing/index-jobs.feature and
// features/indexing/index-coverage.feature for failed and missing folders.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & FolderTestSeeding

/// Both implementations of the catalog ports must behave the same.
enum CatalogKind: CaseIterable, Sendable {
    case fake
    case grdb

    fileprivate func make() throws -> any Catalog {
        switch self {
        case .fake: FakeCatalog()
        case .grdb: try CatalogDatabase(path: ":memory:")
        }
    }
}

private struct Library {
    let catalog: any Catalog
    let root: RootFolder

    init(_ kind: CatalogKind) throws {
        catalog = try kind.make()
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    func add(_ path: String, in parentID: Int64? = nil, _ state: IndexState = .notIndexed) throws -> Int64 {
        try catalog.seedFolder(parentID: parentID ?? root.id, path: path, indexState: state).id
    }

    func addItem(
        _ name: String,
        in folderID: Int64,
        size: Int64 = 100,
        key: Int64 = 1,
        isPhoto: Bool = true
    ) throws {
        let folder = try #require(try catalog.folder(id: folderID))
        try catalog.upsertMediaItems([
            MediaItemDraft(
                volumeID: root.volumeID,
                folderID: folderID,
                kind: isPhoto ? .photo : .unsupported,
                path: try RelativePath(folder.path.displayPath + "/" + name),
                randomKey: try #require(RandomKey(key)),
                metadata: isPhoto
                    ? .photo(try PhotoMetadata(captureDate: 1, width: 10, height: 20, orientation: .up))
                    : .unsupported,
                fileSize: size,
                modifiedAt: 1_000,
                dateAdded: 5_000
            ),
        ])
    }

    func queue(_ scope: IndexScope) throws {
        _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(scope)
    }

    func state(_ id: Int64) throws -> IndexState? {
        try catalog.folder(id: id)?.indexState
    }

    func failure(_ id: Int64) throws -> FolderFailure? {
        try catalog.folder(id: id)?.failure
    }
}

@Test(arguments: CatalogKind.allCases)
func pausingShowsOnlyFoldersWithResultsAsStale(kind: CatalogKind) throws {
    let library = try Library(kind)
    let untouched = try library.add("Library/Untouched")
    let partial = try library.add("Library/Partial")
    let earlier = try library.add("Library/Earlier")
    try library.queue(try .folders([earlier]))
    _ = try library.catalog.startNextIndexJob()
    _ = try library.catalog.markFolderIndexed(folderID: earlier, checkedAt: 1_234)
    _ = try library.catalog.completeActiveIndexJob()
    #expect(try library.catalog.folder(id: earlier)?.lastCheckedAt == 1_234)

    try library.queue(.everything)
    _ = try library.catalog.startNextIndexJob()
    try library.addItem("a.jpg", in: partial)
    _ = try library.catalog.interruptActiveIndexJob()

    #expect(try library.state(untouched) == .notIndexed)
    #expect(try library.state(partial) == .stale)
    #expect(try library.state(earlier) == .stale)
    #expect(try library.catalog.folder(id: earlier)?.lastCheckedAt == 1_234)
}

@Test(arguments: CatalogKind.allCases)
func failedFolderIsLeftOutUntilTheNextJob(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let bad = try library.add("Library/Bad")
    let inner = try library.add("Library/Bad/Inner", in: bad)
    let deep = try library.add("Library/Bad/Inner/Deep", in: inner)
    let good = try library.add("Library/Good")
    try library.queue(.everything)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: library.root.id, checkedAt: 1)

    let stopped = try catalog.recordFolderFailure(folderID: bad, failure: .permissionDenied)
    #expect(stopped == [inner, deep])
    #expect(try library.failure(bad) == .permissionDenied)
    for id in [bad, inner, deep] {
        #expect(try library.state(id) == .notIndexed)
    }
    #expect(try library.failure(inner) == nil)
    #expect(try library.state(good) == .indexing)
    #expect(throws: CatalogError.indexScopeIncomplete) {
        _ = try catalog.completeActiveIndexJob()
    }

    _ = try catalog.interruptActiveIndexJob()
    _ = try catalog.startNextIndexJob()
    #expect(try library.state(good) == .indexing)
    for id in [bad, inner, deep] {
        #expect(try library.state(id) == .notIndexed)
    }

    _ = try catalog.markFolderIndexed(folderID: good, checkedAt: 2)
    #expect(try catalog.completeActiveIndexJob()?.status == .completed)
    #expect(try catalog.failedFolders().map(\.id) == [bad])
    let coverage = try GetIndexCoverage(store: catalog).execute()
    #expect(coverage.failedFolders.map(\.id) == [bad])
    #expect(!coverage.isComplete)

    // Retrying tries the folder and what was skipped inside it, and nothing else.
    let retried = try #require(
        try ChooseIndexScope(store: catalog, writer: catalog).executeFailed()
    )
    #expect(retried.changes.map(\.folderID) == [bad, inner, deep])
    #expect(try library.failure(bad) == nil)
    #expect(try library.state(bad) == .indexing)
    #expect(try library.state(good) == .indexed)
}

@Test(arguments: CatalogKind.allCases)
func oneFailedFolderCanBeRetriedAlone(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let first = try library.add("Library/First", .notIndexed)
    let inner = try library.add("Library/First/Inner", in: first)
    let second = try library.add("Library/Second", .notIndexed)
    try library.queue(.everything)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: library.root.id, checkedAt: 1)
    for id in [first, second] {
        _ = try catalog.recordFolderFailure(folderID: id, failure: .timedOut)
    }
    _ = try catalog.completeActiveIndexJob()

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    let retried = try #require(try choose.executeFailed(onlyFolderID: first))
    #expect(retried.changes.map(\.folderID) == [first, inner])
    #expect(try library.failure(first) == nil)
    #expect(try library.failure(second) == .timedOut)
}

@Test(arguments: CatalogKind.allCases)
func aFolderThatDidNotFailIsNotRetried(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let bad = try library.add("Library/Bad")
    let fine = try library.add("Library/Fine")
    try library.queue(.folders([bad]))
    _ = try catalog.startNextIndexJob()
    _ = try catalog.recordFolderFailure(folderID: bad, failure: .timedOut)
    _ = try catalog.completeActiveIndexJob()

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    #expect(try choose.executeFailed(onlyFolderID: fine) == nil)
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try library.failure(bad) == .timedOut)
}

@Test(arguments: CatalogKind.allCases)
func retryingWithoutFailedFoldersQueuesNothing(kind: CatalogKind) throws {
    let library = try Library(kind)
    let choose = ChooseIndexScope(store: library.catalog, writer: library.catalog)
    #expect(try choose.executeFailed() == nil)
    #expect(try library.catalog.activeIndexJob() == nil)
}

@Test(arguments: CatalogKind.allCases)
func missingFoldersDoNotCountAndAreNotIndexed(kind: CatalogKind) throws {
    let library = try Library(kind)
    let gone = try library.add("Library/Gone", .stale)
    _ = try library.catalog.markFolderMissing(folderID: gone)
    #expect(try library.catalog.folderIndexStateCounts() == [.notIndexed: 1])

    try library.queue(.everything)
    _ = try library.catalog.startNextIndexJob()
    #expect(try library.state(gone) == .stale)
    _ = try library.catalog.markFolderIndexed(folderID: library.root.id, checkedAt: 1)
    #expect(try library.catalog.completeActiveIndexJob()?.status == .completed)
    #expect(try GetIndexCoverage(store: library.catalog).execute().isComplete)
}

@Test(arguments: CatalogKind.allCases)
func abandoningDeletesTheJobAndStopsItsFolders(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let chosen = try library.add("Library/Chosen")
    let other = try library.add("Library/Other")
    #expect(try catalog.abandonActiveIndexJob() == nil)

    try library.queue(try .folders([chosen]))
    let queued = try #require(try catalog.activeIndexJob())
    #expect(try catalog.abandonActiveIndexJob()?.id == queued.id)
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try library.state(chosen) == .notIndexed)

    try library.queue(try .folders([chosen]))
    _ = try catalog.startNextIndexJob()
    #expect(throws: CatalogError.indexJobAlreadyActive) {
        _ = try catalog.abandonActiveIndexJob()
    }
    #expect(try library.state(chosen) == .indexing)
    _ = try catalog.interruptActiveIndexJob()
    #expect(try catalog.abandonActiveIndexJob() != nil)

    try library.queue(try .folders([other]))
    #expect(try catalog.activeIndexJob()?.status == .queued)
}

@Test(arguments: CatalogKind.allCases)
func folderFoundByAJobIsIndexedEvenIfItWasOnlyListedBefore(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    func find(_ name: String, _ state: IndexState) throws -> IndexState {
        try catalog.upsertFolder(
            volumeID: library.root.volumeID,
            parentID: library.root.id,
            path: try RelativePath("Library/" + name),
            indexState: state
        ).indexState
    }
    #expect(try find("Listed", .notIndexed) == .notIndexed)
    #expect(try find("Listed", .indexing) == .indexing)
    // A rescan finds it too, but only an index job may start indexing.
    #expect(try find("Seen", .notIndexed) == .notIndexed)
    #expect(try find("Seen", .notIndexed) == .notIndexed)

    let bad = try find("Bad", .indexing)
    #expect(bad == .indexing)
    let badID = try #require(try catalog.folders().first { $0.displayName == "Bad" }?.id)
    _ = try catalog.recordFolderFailure(folderID: badID, failure: .unreadable)
    #expect(try find("Bad", .indexing) == .notIndexed)
    #expect(try library.failure(badID) == .unreadable)
}

@Test(arguments: CatalogKind.allCases)
func missingFolderIsNeitherIndexedNorListedAsFailed(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let gone = try library.add("Library/Gone")
    let bad = try library.add("Library/Bad")
    try library.queue(.everything)
    _ = try catalog.startNextIndexJob()
    _ = try catalog.recordFolderFailure(folderID: gone, failure: .unreadable)
    _ = try catalog.recordFolderFailure(folderID: bad, failure: .unreadable)
    #expect(try catalog.failedFolders().map(\.id) == [bad, gone])

    _ = try catalog.markFolderMissing(folderID: gone)
    #expect(try catalog.failedFolders().map(\.id) == [bad])

}

@Test(arguments: CatalogKind.allCases)
func fileNearAKeyIsPresentNotEmptyAndOutsideTheFolder(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    // Everything below a folder is left out with it, but not one whose name
    // only starts the same.
    let bad = try library.add("Library/Bad")
    let deep = try library.add("Library/Bad/A", in: bad)
    let deeper = try library.add("Library/Bad/A/B", in: deep)
    let similar = try library.add("Library/Bad 2")
    let low = try #require(RandomKey(0))
    let high = try #require(RandomKey(50))
    #expect(try catalog.presentItemPath(near: low, outside: [], notDirectlyIn: nil) == nil)

    try library.addItem("empty.jpg", in: similar, size: 0, key: 5)
    try library.addItem("never-read.jpg", in: similar, key: 4, isPhoto: false)
    try library.addItem("gone.jpg", in: similar, key: 6)
    let gone = try #require(
        try catalog.mediaItems(inFolder: similar).first { $0.displayName == "gone.jpg" }
    )
    try catalog.markMediaItemsMissing(ids: [gone.id])
    try library.addItem("inside.jpg", in: bad, key: 7)
    try library.addItem("deep.jpg", in: deep, key: 8)
    try library.addItem("deeper.jpg", in: deeper, key: 9)
    #expect(try catalog.presentItemPath(near: low, outside: [bad], notDirectlyIn: nil) == nil)
    #expect(try catalog.presentItemPath(near: low, outside: [], notDirectlyIn: nil)?.lastComponent == "inside.jpg")

    try library.addItem("first.jpg", in: similar, key: 10)
    try library.addItem("second.jpg", in: similar, key: 60)
    #expect(try catalog.presentItemPath(near: low, outside: [bad], notDirectlyIn: nil)?.lastComponent == "first.jpg")
    #expect(try catalog.presentItemPath(near: high, outside: [bad], notDirectlyIn: nil)?.lastComponent == "second.jpg")
    #expect(try catalog.presentItemPath(near: low, outside: [], notDirectlyIn: similar)?
        .lastComponent == "inside.jpg")
    #expect(try catalog.presentItemPath(near: low, outside: [bad], notDirectlyIn: similar) == nil)
    // Leaving out several folders, one of them inside another.
    #expect(try catalog.presentItemPath(near: low, outside: [deeper, bad], notDirectlyIn: nil)?
        .lastComponent == "first.jpg")
    #expect(try catalog.presentItemPath(near: low, outside: [bad, similar], notDirectlyIn: nil) == nil)
    // Above the highest key, the search starts again from the lowest.
    let highest = try #require(RandomKey(.max))
    #expect(try catalog.presentItemPath(near: highest, outside: [bad], notDirectlyIn: nil)?.lastComponent == "first.jpg")
    // It also finds an item right below the key it started at.
    let above = try #require(RandomKey(61))
    #expect(try catalog.presentItemPath(near: above, outside: [bad, deep], notDirectlyIn: nil)?
        .lastComponent == "first.jpg")
    #expect(try catalog.presentItemPath(near: #require(RandomKey(8)), outside: [similar, deep], notDirectlyIn: nil)?
        .lastComponent == "inside.jpg")
}

/// Every name that a random choice finds, in so many tries that it finds all.
private func namesForTheConnectionCheck(
    _ catalog: any CatalogStore, outside: [Int64] = [], notDirectlyIn: Int64? = nil
) throws -> Set<String> {
    var random = SplitMix64(seed: 1)
    return Set(try (0..<200).compactMap { _ in
        try catalog.randomPresentItemPath(using: &random, outside: outside, notDirectlyIn: notDirectlyIn)?
            .lastComponent
    })
}

@Test(arguments: CatalogKind.allCases)
func fileForTheConnectionCheckIsPresentNotEmptyAndOutsideTheFolder(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    // Everything below a folder is left out with it, but not one whose name
    // only starts the same.
    let bad = try library.add("Library/Bad")
    let deep = try library.add("Library/Bad/A", in: bad)
    let deeper = try library.add("Library/Bad/A/B", in: deep)
    let similar = try library.add("Library/Bad 2")
    #expect(try namesForTheConnectionCheck(catalog) == [])

    try library.addItem("empty.jpg", in: similar, size: 0)
    try library.addItem("never-read.jpg", in: similar, isPhoto: false)
    try library.addItem("gone.jpg", in: similar)
    let gone = try #require(
        try catalog.mediaItems(inFolder: similar).first { $0.displayName == "gone.jpg" }
    )
    try catalog.markMediaItemsMissing(ids: [gone.id])
    try library.addItem("inside.jpg", in: bad)
    try library.addItem("deep.jpg", in: deep)
    try library.addItem("deeper.jpg", in: deeper)
    #expect(try namesForTheConnectionCheck(catalog, outside: [bad]) == [])
    #expect(try namesForTheConnectionCheck(catalog) == ["inside.jpg", "deep.jpg", "deeper.jpg"])

    try library.addItem("first.jpg", in: similar)
    try library.addItem("second.jpg", in: similar)
    #expect(try namesForTheConnectionCheck(catalog, outside: [bad]) == ["first.jpg", "second.jpg"])
    #expect(try namesForTheConnectionCheck(catalog, outside: [deep], notDirectlyIn: similar) == ["inside.jpg"])
    #expect(try namesForTheConnectionCheck(catalog, outside: [bad], notDirectlyIn: similar) == [])
    // Leaving out several folders, one of them inside another.
    #expect(try namesForTheConnectionCheck(catalog, outside: [deeper, bad]) == ["first.jpg", "second.jpg"])
    #expect(try namesForTheConnectionCheck(catalog, outside: [bad, similar]) == [])
}
