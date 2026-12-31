import Foundation
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for features/browsing/sort-order.feature.

private func makeSortStore() throws -> (FolderSortPreferenceStore, UserDefaults, String) {
    let suite = "chidori.sort-order.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return (FolderSortPreferenceStore(defaults: defaults), defaults, suite)
}

@Test func folderSortTextNamesAndPreferenceStoreRoundTrip() throws {
    #expect(FolderSortText.name(for: .filename) == "Filename")
    #expect(FolderSortText.name(for: .captureDate) == "Capture Date")
    #expect(FolderSortOrder(rawValue: "dateModified").map(FolderSortText.name) == "Date Modified")
    #expect(FolderSortText.name(for: .dateAdded) == "Date Added")
    #expect(FolderSortText.name(for: .random) == "Random")

    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(store.load() == .filename)
    store.save(.dateAdded)
    #expect(store.load() == .dateAdded)
    let dateModified = try #require(FolderSortOrder(rawValue: "dateModified"))
    store.save(dateModified)
    #expect(store.load() == dateModified)
    defaults.set("bogus", forKey: FolderSortPreferenceStore.defaultsKey)
    #expect(store.load() == .filename)
}

/// The uniform random order of folder 1 with the seed the app has now.
private func shuffledOrder(_ environment: AppEnvironment) async throws -> [Int64] {
    let catalog = try #require(environment.catalogStore as? any ShuffleCatalog)
    let read = try await catalog.shuffleInput(
        of: Population(folderID: 1), for: .uniform, checkCancellation: {})
    return try OrderingSession(
        of: Population(folderID: 1), read: read, configuration: .uniform,
        seed: await environment.shuffle.sessions.seed).snapshot.itemIDs
}

@MainActor
private func indexedSortLibrary(
    sortStore: FolderSortPreferenceStore,
    folderPageSize: Int = 512
) async throws -> (
    environment: AppEnvironment,
    model: AppModel,
    itemIDs: [Int64],
    directory: URL
) {
    let directory = try makeTemporaryDirectory()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "z.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        folderPageSize: folderPageSize
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let model = AppModel(
        openEnvironment: { environment },
        sortPreferenceStore: sortStore
    )
    await model.start()
    await model.selectFolder(1)
    let ids = try environment.catalogStore.mediaItemIDs(inFolder: 1, sortedBy: .filename)
    return (environment, model, ids, directory)
}

@MainActor
@Test func appModelChangesAndPersistsSortOrderPreservingSelection() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, model, itemIDs, directory) = try await indexedSortLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(model.folderSortOrder == .filename)
    let names = try #require(model.folderContents?.items.map(\.displayName))
    #expect(names == ["a.jpg", "b.jpg", "z.jpg"])
    #expect(model.folderContents?.snapshot.itemIDs == itemIDs)

    let selectedID = try #require(itemIDs.dropFirst().first)
    model.selectItem(selectedID)
    await model.setFolderSortOrder(.random)
    #expect(model.sortError == nil)
    #expect(model.folderSortOrder == .random)
    #expect(store.load() == .random)
    let expectedRandom = try await shuffledOrder(environment)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)
    #expect(model.folderContents?.items.map(\.id) == expectedRandom)
    #expect(model.selectedItemID == selectedID)
    #expect(model.folderContents?.items.contains { $0.id == selectedID } == true)

    let reopened = AppModel(openEnvironment: { environment }, sortPreferenceStore: store)
    await reopened.start()
    #expect(reopened.folderSortOrder == .random)
    #expect(reopened.folderContents?.snapshot.itemIDs == expectedRandom)
}

/// Wraps a catalog store and holds the first `mediaItemIDs(inFolder:)` call
/// until the test releases it, to force a deterministic load/sort race.
private final class GatedSortStore: CatalogStore, @unchecked Sendable {
    private let base: any CatalogStore
    private let lock = NSLock()
    private var armed = false
    private var consumed = false
    private let gate = ReadGate()

    init(base: any CatalogStore) {
        self.base = base
    }

    var didEnter: Bool { gate.didEnter }

    func arm() {
        lock.lock()
        armed = true
        consumed = false
        lock.unlock()
    }

    func releaseGate() {
        gate.release()
    }

    private func gateIfArmed() {
        lock.lock()
        let shouldWait = armed && !consumed
        if shouldWait {
            consumed = true
        }
        lock.unlock()
        if shouldWait {
            gate.pass()
        }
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
        gateIfArmed()
        return try base.mediaItemIDs(inFolder: folderID)
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        try base.mediaItems(ids: ids)
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

private func withGatedFolderPage(
    _ environment: AppEnvironment,
    store: GatedSortStore,
    pageSize: Int = 512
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
        getFolderContentsPage: GetFolderContentsPage(store: store, pageSize: pageSize),
        getMediaItems: environment.getMediaItems,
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
@Test func inFlightLibraryLoadCannotOverwriteSortChange() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, _, itemIDs, directory) = try await indexedSortLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    let gated = GatedSortStore(base: environment.catalogStore)
    let appEnvironment = withGatedFolderPage(environment, store: gated)
    let model = AppModel(
        openEnvironment: { appEnvironment },
        sortPreferenceStore: store
    )
    await model.start()
    await model.selectFolder(1)
    #expect(model.folderContents?.snapshot.itemIDs == itemIDs)

    gated.arm()
    let backgroundLoad = Task {
        await model.loadLibrary(using: appEnvironment, refreshing: .everything)
    }
    await waitUntil { gated.didEnter }
    await model.setFolderSortOrder(.random)
    let expectedRandom = try await shuffledOrder(environment)
    #expect(model.folderSortOrder == .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)

    gated.releaseGate()
    _ = await backgroundLoad.value
    #expect(model.folderSortOrder == .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)

    // A fresh load after the sort change also keeps the new order.
    await model.loadLibrary(using: appEnvironment, refreshing: .everything)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)
}

@MainActor
@Test func inFlightLibraryLoadCannotOverwriteReshuffle() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, _, itemIDs, directory) = try await indexedSortLibrary(sortStore: store)
    defer { try? FileManager.default.removeItem(at: directory) }

    let gated = GatedSortStore(base: environment.catalogStore)
    let appEnvironment = withGatedFolderPage(environment, store: gated)
    let model = AppModel(
        openEnvironment: { appEnvironment },
        sortPreferenceStore: store
    )
    await model.start()
    await model.selectFolder(1)
    #expect(model.folderContents?.snapshot.itemIDs == itemIDs)

    gated.arm()
    let backgroundLoad = Task {
        await model.loadLibrary(using: appEnvironment, refreshing: .everything)
    }
    await waitUntil { gated.didEnter }
    await model.reshuffleCurrentFolder()
    let expectedRandom = try await shuffledOrder(environment)
    #expect(model.folderSortOrder == .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)

    gated.releaseGate()
    _ = await backgroundLoad.value
    #expect(model.folderSortOrder == .random)
    #expect(model.folderContents?.snapshot.itemIDs == expectedRandom)
}

@MainActor
@Test func lazyLoadedPagesFollowTheCurrentSortOrder() async throws {
    let (store, defaults, suite) = try makeSortStore()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (environment, model, itemIDs, directory) = try await indexedSortLibrary(
        sortStore: store,
        folderPageSize: 1
    )
    defer { try? FileManager.default.removeItem(at: directory) }

    // With the first of these seeds, a photo that isn't loaded yet comes first.
    for seed in UInt64(0)..<20 where model.folderContents?.snapshot.itemIDs.first == itemIDs.first {
        await model.applyShuffleSettings(
            ShuffleSettingsChange(settings: .uniform, seed: .given(ShuffleSeed(rawValue: seed))))
    }
    let expected = try await shuffledOrder(environment)
    #expect(model.folderContents?.snapshot.itemIDs == expected)
    // The item loaded before the change stays loaded, in its new position.
    let loaded = Set(expected.prefix(1) + itemIDs.prefix(1))
    #expect(loaded.count == 2)
    #expect(model.folderContents?.items.map(\.id) == expected.filter(loaded.contains))

    model.loadItemsIfNeeded(ids: expected)
    await waitUntil { model.folderContents?.items.count == expected.count }
    #expect(model.folderContents?.items.map(\.id) == expected)
}


@Test func ephemeralFolderSortPreferenceStoreNeverTouchesUserDefaults() {
    let store = FolderSortPreferenceStore.ephemeral()
    #expect(store.load() == .filename)
    store.save(.dateAdded)
    #expect(store.load() == .dateAdded)
    let independent = FolderSortPreferenceStore.ephemeral(initial: .random)
    #expect(independent.load() == .random)
    independent.save(.filename)
    #expect(independent.load() == .filename)
    #expect(store.load() == .dateAdded)
}
