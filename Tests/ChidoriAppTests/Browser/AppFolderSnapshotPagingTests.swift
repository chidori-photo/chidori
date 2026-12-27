// Covers features/browsing/id-snapshot.feature, and an open folder's new name in
// features/indexing/name-conflicts.feature. Late details of a refused label are in
// features/labeling/color-labels.feature.
import AppKit
import Foundation
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func indexedFiveItemFolder() async throws -> (AppEnvironment, Folder, URL) {
    let directory = try makeTemporaryDirectory()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let entries = ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"].map {
        FileEntry(name: $0, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
    }
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library/Photos": entries])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        folderPageSize: 2
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    return (environment, folder, directory)
}

@MainActor
@Test func appModelLoadsSnapshotAndLazilyMergesRequestedItems() async throws {
    let (environment, folder, directory) = try await indexedFiveItemFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)

    let initial = try #require(model.folderContents)
    #expect(initial.snapshot.itemIDs.count == 5)
    #expect(initial.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    let ids = initial.snapshot.itemIDs
    model.loadItemsIfNeeded(ids: [ids[2], ids[4]])
    await waitUntil { model.folderContents?.items.count == 4 }
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg", "c.jpg", "e.jpg"])

    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let collectionView = NSCollectionView()
    coordinator.collectionView = collectionView
    coordinator.update(
        source: .folder(folder.id),
        snapshot: initial.snapshot,
        loadedItems: initial.loadedItems,
        selection: MediaSelection(),
        accessibilityLabel: "Grid"
    )
    #expect(coordinator.collectionView(collectionView, numberOfItemsInSection: 0) == 5)
    coordinator.tearDown()
}

private final class FailingMediaIDStore: CatalogStore, @unchecked Sendable {
    private let base: any CatalogStore
    private let shouldFail: Bool
    private let lock = NSLock()
    private var calls = 0

    init(base: any CatalogStore, shouldFail: Bool = true) {
        self.base = base
        self.shouldFail = shouldFail
    }

    var mediaLookupCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        try base.volume(matching: identity)
    }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? { try base.folder(id: id) }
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
        try base.mediaItemIDs(inFolder: folderID)
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        lock.lock()
        calls += 1
        lock.unlock()
        if shouldFail {
            throw CatalogError.storageFailure
        }
        return try base.mediaItems(ids: ids)
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

private func withFailingMediaLookups(
    _ environment: AppEnvironment,
    store: FailingMediaIDStore
) -> AppEnvironment {
    AppEnvironment(
        catalogStore: environment.catalogStore,
        folderLocationResolver: environment.folderLocationResolver,
        addRootFolder: environment.addRootFolder,
        chooseIndexScope: environment.chooseIndexScope,
        chooseIndexSubtrees: environment.chooseIndexSubtrees,
        getIndexCoverage: environment.getIndexCoverage,
        getVolumeStatus: environment.getVolumeStatus,
        getLibrarySnapshot: environment.getLibrarySnapshot,
        getLibraryFolders: environment.getLibraryFolders,
        listSubfolders: environment.listSubfolders,
        getFolderContents: environment.getFolderContents,
        getFolderContentsPage: environment.getFolderContentsPage,
        getMediaItems: GetMediaItems(store: store),
        setFolderColorLabel: environment.setFolderColorLabel,
        undoableChanges: environment.undoableChanges,
        photoKeywords: environment.photoKeywords,
        filterMediaItems: environment.filterMediaItems,
        shuffle: environment.shuffle,
        resolveMediaItemAction: environment.resolveMediaItemAction,
        mediaItemActionPerformer: environment.mediaItemActionPerformer,
        indexer: environment.indexer,
        thumbnailService: environment.thumbnailService,
        thumbnailRequestBuilder: environment.thumbnailRequestBuilder,
        thumbnailDecoding: environment.thumbnailDecoding,
        largePhotos: environment.largePhotos
    )
}

@MainActor
@Test func appModelMarksUnknownAndFailedSnapshotItemsUnavailable() async throws {
    let (environment, folder, directory) = try await indexedFiveItemFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let ids = try #require(model.folderContents?.snapshot.itemIDs)

    model.loadItemsIfNeeded(ids: [999_999])
    await waitUntil { model.unavailableItemIDs.contains(999_999) }
    #expect(model.unavailableItemIDs.contains(999_999))
    #expect(model.folderContents?.items.count == 2)

    let store = FailingMediaIDStore(base: environment.catalogStore)
    let failing = withFailingMediaLookups(environment, store: store)
    let failingModel = AppModel(openEnvironment: { failing })
    await failingModel.start()
    await failingModel.selectFolder(folder.id)
    failingModel.loadItemsIfNeeded(ids: [ids[2]])
    await waitUntil { failingModel.unavailableItemIDs.contains(ids[2]) }
    #expect(failingModel.unavailableItemIDs.contains(ids[2]))
    #expect(failingModel.folderContents?.items.count == 2)
    #expect(store.mediaLookupCalls == 1)

    failingModel.loadItemsIfNeeded(ids: [ids[2]])
    // Nothing is queued, so no read can follow later.
    #expect(failingModel.queuedItemLoadIDs.isEmpty)
    #expect(store.mediaLookupCalls == 1)

    let countingStore = FailingMediaIDStore(base: environment.catalogStore, shouldFail: false)
    let counting = withFailingMediaLookups(environment, store: countingStore)
    let countingModel = AppModel(openEnvironment: { counting })
    await countingModel.start()
    await countingModel.selectFolder(folder.id)
    countingModel.loadItemsIfNeeded(ids: [ids[2]])
    countingModel.loadItemsIfNeeded(ids: [ids[4]])
    await waitUntil { countingModel.folderContents?.items.count == 4 }
    #expect(countingModel.folderContents?.items.map(\.id) == [ids[0], ids[1], ids[2], ids[4]])
    #expect(countingStore.mediaLookupCalls == 1)
}

@MainActor
@Test func gridRebuildsSelectionWhenSnapshotRevisionReordersEqualCount() async throws {
    let (environment, folder, directory) = try await indexedFiveItemFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let contents = try #require(model.folderContents)
    let ids = contents.snapshot.itemIDs
    let items = LoadedMediaItems(try environment.getMediaItems.execute(ids: ids))
    let reversed = try MediaIDSnapshot(folderID: folder.id, itemIDs: Array(ids.reversed()))

    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let collectionView = NSCollectionView()
    coordinator.collectionView = collectionView
    coordinator.update(
        source: .folder(folder.id),
        snapshot: contents.snapshot,
        snapshotRevision: 1,
        loadedItems: items,
        unavailableItemIDs: [],
        selection: MediaSelection(ids[1]),
        accessibilityLabel: "Grid"
    )
    #expect(coordinator.selectedIndexPath == IndexPath(item: 1, section: 0))

    coordinator.update(
        source: .folder(folder.id),
        snapshot: reversed,
        snapshotRevision: 2,
        loadedItems: items,
        unavailableItemIDs: [],
        selection: MediaSelection(ids[1]),
        accessibilityLabel: "Grid"
    )
    #expect(coordinator.selectedIndexPath == IndexPath(item: 3, section: 0))
    coordinator.tearDown()
}

/// The folder's name got a new spelling, but the window hasn't refreshed yet.
@MainActor
@Test func scrollingLoadsItemsOfAFolderThatGotANewSpelling() async throws {
    let (environment, folder, directory) = try await indexedFiveItemFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let catalog = try #require(environment.catalogStore as? any CatalogWriter)
    _ = try catalog.upsertFolder(
        volumeID: folder.volumeID,
        parentID: folder.parentID,
        path: try RelativePath("Library/PHOTOS"),
        foundBy: .other
    )

    model.loadItemsIfNeeded(ids: [ids[2]])
    await waitUntil { model.folderContents?.items.count == 3 || !model.unavailableItemIDs.isEmpty }
    #expect(model.folderContents?.items.last?.path.displayPath == "Library/PHOTOS/c.jpg")
    #expect(model.unavailableItemIDs.isEmpty)
}

/// Starts what the window does after a refused label, and returns once it has read the
/// selected photos but not yet shown them.
@MainActor
private func readSelectedItems(of folder: LargeFolder, until gate: ReadGate) async throws -> Task<Void, Never> {
    folder.probe.afterNextItemsRead { gate.pass() }
    let reading = Task { await folder.model.readSelectedItems(using: folder.environment) }
    await waitUntil { gate.didEnter }
    try #require(gate.didEnter)
    return reading
}

@MainActor
@Test func lateDetailsOfARefusedLabelStayOutOfTheNextFolder() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    let gate = ReadGate()
    defer { gate.release() }
    let reading = try await readSelectedItems(of: folder, until: gate)
    await model.selectFolder(folder.travel.id)
    try #require(model.folderContents?.folder?.id == folder.travel.id)
    gate.release()
    await reading.value
    #expect(model.folderContents?.loadedItems.count == 0)
}

@MainActor
@Test func lateDetailsOfARefusedLabelDoNotReplaceNewerOnes() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    let ids = Array(model.selection.itemIDs)
    let gate = ReadGate()
    defer { gate.release() }
    let reading = try await readSelectedItems(of: folder, until: gate)
    _ = try await folder.environment.undoableChanges.setColorLabels(
        try folder.environment.catalogStore.mediaItems(ids: ids), label: .green)
    await model.refreshLibrary()
    try #require(folder.items.map(\.colorLabel) == [.green, .green])
    gate.release()
    await reading.value
    #expect(folder.items.map(\.colorLabel) == [.green, .green])
}

/// The next refresh takes it out of the view.
@MainActor
@Test func detailsOfAPhotoThatLeftTheFolderAreNotShownAfterARefusedLabel() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let moved = try #require(browser.shown.first)
    model.selectItem(moved)
    try browser.move(moved, to: browser.other)
    await model.readSelectedItems(using: browser.environment)
    #expect(model.folderContents?.loadedItems[moved]?.folderID == browser.trip.id)
}
