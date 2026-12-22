// Covers features/browsing/id-snapshot.feature, and an open folder's new name in
// features/indexing/name-conflicts.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func pagedRoot<C: CatalogStore & CatalogWriter>(_ catalog: C) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
}

private func pagedDraft(folder: Folder, name: String, key: Int64) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: .photo,
        path: try RelativePath(folder.path.displayPath + "/\(name)"),
        randomKey: try #require(RandomKey(key)),
        metadata: .photo(try PhotoMetadata(captureDate: 100, width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
}

private func seedPagedItems<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws -> Folder {
    let root = try pagedRoot(catalog)
    let folder = Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    )
    try catalog.upsertMediaItems([
        try pagedDraft(folder: folder, name: "z.jpg", key: 1),
        try pagedDraft(folder: folder, name: "a.jpg", key: 2),
        try pagedDraft(folder: folder, name: "c.jpg", key: 3),
        try pagedDraft(folder: folder, name: "b.jpg", key: 4),
        try pagedDraft(folder: folder, name: "e.jpg", key: 5),
    ])
    return folder
}

private func assertPagedContentsContract<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws {
    let folder = try seedPagedItems(catalog)
    let all = try catalog.mediaItems(inFolder: folder.id)
    let idsByName = Dictionary(uniqueKeysWithValues: all.map { ($0.displayName, $0.id) })
    let expectedNames = ["a.jpg", "b.jpg", "c.jpg", "e.jpg", "z.jpg"]
    let expectedIDs = try expectedNames.map { try #require(idsByName[$0]) }

    let page = try GetFolderContentsPage(store: catalog, pageSize: 2).execute(folderID: folder.id)
    #expect(page.folder.id == folder.id)
    #expect(page.snapshot.itemIDs == expectedIDs)
    #expect(page.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    let remainingIDs = [expectedIDs[4], expectedIDs[1]]
    let requested = try GetMediaItems(store: catalog).execute(ids: remainingIDs)
    #expect(requested.map(\.id) == remainingIDs)
    let withUnknown = try GetMediaItems(store: catalog).execute(ids: [expectedIDs[0], 999_999, expectedIDs[3]])
    #expect(withUnknown.map(\.displayName) == ["a.jpg", "e.jpg"])
    #expect(try GetMediaItems(store: catalog).execute(ids: []).isEmpty)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try GetMediaItems(store: catalog).execute(ids: [0])
    }

    let byIDs = try catalog.mediaItems(ids: remainingIDs)
    #expect(byIDs.map(\.id).sorted() == remainingIDs.sorted())
    #expect(try catalog.mediaItems(ids: [999_999]).isEmpty)

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try GetFolderContentsPage(store: catalog, pageSize: 2).execute(folderID: 999_999)
    }
}

@Test func fakeCatalogSatisfiesPagedSnapshotContract() throws {
    try assertPagedContentsContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesPagedSnapshotContract() throws {
    try assertPagedContentsContract(try CatalogDatabase(path: ":memory:"))
}

@Test func legacyFolderContentsIncludeSnapshotForEveryItem() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let folder = try seedPagedItems(catalog)
    let contents = try GetFolderContents(store: catalog).execute(folderID: folder.id)
    #expect(contents.snapshot.itemIDs == contents.items.map(\.id))
    #expect(contents.items.map(\.displayName) == ["a.jpg", "b.jpg", "c.jpg", "e.jpg", "z.jpg"])
}

private final class MutatedPageStore: CatalogStore, @unchecked Sendable {
    let base: FakeCatalog
    let foreignID: Int64
    let dropID: Int64
    /// The folder as an earlier read found it.
    var staleFolder: Folder?

    init(base: FakeCatalog, foreignID: Int64, dropID: Int64) {
        self.base = base
        self.foreignID = foreignID
        self.dropID = dropID
    }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        try base.volume(matching: identity)
    }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? {
        try staleFolder ?? base.folder(id: id)
    }
    func folders() throws -> [Folder] { try base.folders() }
    func folderIndexStateCounts() throws -> [IndexState: Int] {
        try base.folderIndexStateCounts()
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        try base.chosenFolderIndexStateCounts()
    }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        try base.mediaItems(inFolder: folderID)
    }
    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] {
        var ids = try base.mediaItemIDs(inFolder: folderID)
        if !ids.contains(foreignID) { ids.append(foreignID) }
        return ids
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        try base.mediaItems(ids: ids).filter { $0.id != dropID }
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

@Test func pagedContentsFilterForeignItemsAndTolerateRowRemovalBetweenReads() throws {
    let fake = FakeCatalog()
    let root = try pagedRoot(fake)
    let rootFolder = Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    )
    let child = try fake.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Child"),
        indexState: .indexed
    )
    try fake.upsertMediaItems([
        try pagedDraft(folder: rootFolder, name: "a.jpg", key: 1),
        try pagedDraft(folder: rootFolder, name: "b.jpg", key: 2),
        try pagedDraft(folder: child, name: "child.jpg", key: 3),
    ])
    let rootItems = try fake.mediaItems(inFolder: root.id)
    let childID = try #require(try fake.mediaItems(inFolder: child.id).first?.id)
    let dropID = try #require(rootItems.first?.id)
    let store = MutatedPageStore(base: fake, foreignID: childID, dropID: dropID)

    let page = try GetFolderContentsPage(store: store, pageSize: 10)
        .execute(folderID: root.id)
    #expect(page.snapshot.itemIDs.count == 3)
    #expect(page.items.map(\.displayName) == ["b.jpg"])
    #expect(page.items.allSatisfy { $0.folderID == root.id })
}

@Test func pageShowsItemsOfAFolderThatGotANewSpellingBetweenReads() throws {
    let fake = FakeCatalog()
    let root = try pagedRoot(fake)
    let trip = try fake.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Trip"),
        indexState: .indexed
    )
    try fake.upsertMediaItems([try pagedDraft(folder: trip, name: "a.jpg", key: 1)])
    let itemID = try #require(try fake.mediaItems(inFolder: trip.id).first?.id)
    let store = MutatedPageStore(base: fake, foreignID: itemID, dropID: 0)
    store.staleFolder = trip
    _ = try fake.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/TRIP"),
        indexState: .notIndexed
    )

    let page = try GetFolderContentsPage(store: store).execute(folderID: trip.id)
    #expect(page.items.map(\.path.displayPath) == ["Library/TRIP/a.jpg"])
}

/// An order can be older than the details read for it. Whatever moved out of the
/// open folder meanwhile must not be shown.
@Test func aPageHasItemsOfSubfoldersOnlyIfTheSnapshotDoes() throws {
    let fake = FakeCatalog()
    let root = try pagedRoot(fake)
    func add(_ path: String, in parentID: Int64) throws -> Folder {
        try fake.upsertFolder(
            volumeID: root.volumeID, parentID: parentID, path: try RelativePath(path),
            indexState: .indexed)
    }
    let trip = try add("Library/Trip", in: root.id)
    let day = try add("Library/Trip/Day", in: trip.id)
    let similar = try add("Library/Trip 2", in: root.id)
    try fake.upsertMediaItems([
        try pagedDraft(folder: trip, name: "own.jpg", key: 1),
        try pagedDraft(folder: day, name: "below.jpg", key: 2),
        try pagedDraft(folder: similar, name: "elsewhere.jpg", key: 3),
        try pagedDraft(folder: trip, name: "next page.jpg", key: 4),
    ])
    let ids = try [trip, day, similar].flatMap { try fake.mediaItems(inFolder: $0.id).map(\.id) }
    #expect(ids == [1, 4, 2, 3])
    let page = GetFolderContentsPage(store: fake, pageSize: 3)

    for (includesSubfolders, names) in [(true, ["below.jpg", "own.jpg"]), (false, ["own.jpg"])] {
        let snapshot = try MediaIDSnapshot(
            population: Population(folderID: trip.id, includesSubfolders: includesSubfolders),
            itemIDs: [3, 2, 1, 4])
        let contents = try page.execute(showing: snapshot)
        #expect(contents.folder.id == trip.id)
        #expect(contents.snapshot == snapshot)
        #expect(contents.items.map(\.displayName) == names)
    }
    #expect(throws: CatalogError.folderNotFound(99)) {
        _ = try page.execute(showing: MediaIDSnapshot(folderID: 99, itemIDs: [1]))
    }
}
