import Foundation
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for the scenarios in features/browsing/browser-state.feature.

private struct BrowserStateDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        try VideoMetadata(captureDate: 100, width: 10, height: 20, durationMilliseconds: 1_000, codec: "h264")
    }
}

private struct BrowserStateLibrary {
    let environment: AppEnvironment
    let root: Folder
    let photos: Folder
    let itemsByName: [String: MediaItem]
    let identity: VolumeIdentity
    let directory: URL
}

@MainActor
private func makeBrowserStateLibrary() async throws -> BrowserStateLibrary {
    let directory = try makeTemporaryDirectory()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "root.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "c.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "clip.mkv", kind: .regularFile, fileSize: 200, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: BrowserStateDecoder()
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let folders = try environment.catalogStore.folders()
    let root = try #require(folders.first(where: { $0.path.displayPath == "Library" }))
    let photos = try #require(folders.first(where: { $0.path.displayPath == "Library/Photos" }))
    let items = try environment.catalogStore.mediaItems(inFolder: photos.id)
    let itemsByName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
    return BrowserStateLibrary(
        environment: environment,
        root: root,
        photos: photos,
        itemsByName: itemsByName,
        identity: identity,
        directory: directory
    )
}

@MainActor
private func makeBrowserStateModel(
    environment: AppEnvironment,
    store: BrowserStateStore,
    delay: Duration = .milliseconds(10)
) -> AppModel {
    AppModel(
        openEnvironment: { environment },
        browserStateStore: store,
        browserStateSaveDelay: delay
    )
}

private func savedState(
    library: BrowserStateLibrary,
    folderID: Int64,
    folderCanonicalKey: String? = nil,
    selectedItemID: Int64? = nil,
    selectedItemCanonicalKey: String? = nil,
    gridScroll: BrowserScrollAnchor? = nil,
    filmstripScroll: BrowserScrollAnchor? = nil,
    volumeIdentityKey: String? = nil,
    rootCanonicalKey: String? = nil
) -> PersistedBrowserState {
    PersistedBrowserState(
        volumeIdentityKey: volumeIdentityKey ?? library.identity.canonicalKey,
        rootCanonicalKey: rootCanonicalKey ?? library.root.path.canonicalKey,
        folderID: folderID,
        folderCanonicalKey: folderCanonicalKey ?? library.photos.path.canonicalKey,
        selectedItemID: selectedItemID,
        selectedItemCanonicalKey: selectedItemCanonicalKey,
        gridScroll: gridScroll,
        filmstripScroll: filmstripScroll
    )
}

@MainActor
@Test func relaunchRestoresFolderSelectionAndScrollAnchors() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let store = BrowserStateStore.ephemeral()
    let model = makeBrowserStateModel(environment: library.environment, store: store)
    await model.start()
    #expect(model.selectedFolderID == library.root.id)
    #expect(model.browserError == nil)

    let b = try #require(library.itemsByName["b.jpg"])
    let a = try #require(library.itemsByName["a.jpg"])
    await model.selectFolder(library.photos.id)
    #expect(model.selectedFolderID == library.photos.id)
    model.selectItem(b.id)
    let gridAnchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 24
    )
    let filmstripAnchor = BrowserScrollAnchor(
        itemID: a.id,
        itemCanonicalKey: a.path.canonicalKey,
        offsetX: 6,
        offsetY: 0
    )
    model.recordScrollAnchor(gridAnchor, for: .grid)
    model.recordScrollAnchor(filmstripAnchor, for: .filmstrip)

    await waitUntil {
        guard let saved = store.load() else { return false }
        return saved.folderID == library.photos.id
            && saved.selectedItemID == b.id
            && saved.gridScroll == gridAnchor
            && saved.filmstripScroll == filmstripAnchor
    }
    let saved = try #require(store.load())
    #expect(saved.volumeIdentityKey == library.identity.canonicalKey)
    #expect(saved.rootCanonicalKey == library.root.path.canonicalKey)

    let restored = makeBrowserStateModel(environment: library.environment, store: store)
    await restored.start()
    #expect(restored.selectedFolderID == library.photos.id)
    #expect(restored.folderContents?.folder?.id == library.photos.id)
    #expect(restored.selectedItemID == b.id)
    #expect(restored.gridScrollRestore?.anchor == gridAnchor)
    #expect(restored.filmstripScrollRestore?.anchor == filmstripAnchor)
    #expect(restored.browserError == nil)
}

@MainActor
@Test func restoredSelectionOutOfViewShowsItsDetails() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let c = try #require(library.itemsByName["c.jpg"])
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: c.id,
        selectedItemCanonicalKey: c.path.canonicalKey
    ))
    // Only a.jpg is read with the folder.
    let environment = copyStateEnvironment(
        library.environment,
        getFolderContentsPage: GetFolderContentsPage(
            store: library.environment.catalogStore,
            pageSize: 1
        )
    )
    let model = makeBrowserStateModel(environment: environment, store: store)

    await model.start()

    #expect(model.selectedItemID == c.id)
    #expect(model.folderContents?.loadedItems[c.id] == c)
}

@MainActor
@Test func relaunchRestoresSeveralSelectedPhotos() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let store = BrowserStateStore.ephemeral()
    // Only a.jpg is read with the folder, so the others have to be looked up.
    let environment = copyStateEnvironment(
        library.environment,
        getFolderContentsPage: GetFolderContentsPage(store: library.environment.catalogStore, pageSize: 1)
    )
    let model = makeBrowserStateModel(environment: environment, store: store)
    await model.start()
    await model.selectFolder(library.photos.id)
    let items = try ["a.jpg", "b.jpg", "c.jpg"].map { try #require(library.itemsByName[$0]) }
    model.selectItem(items[1].id)
    model.selectAllItems(activating: nil)
    let expected = [items[0], items[2]].sorted { $0.id < $1.id }
        .map { SavedSelectedItem(id: $0.id, canonicalKey: $0.path.canonicalKey) }
    await waitUntil { store.load()?.selectedItemID == items[1].id }
    try #require(store.load()?.otherSelectedItems != nil)
    // Their paths follow once they were looked up.
    await waitUntil { store.load()?.otherSelectedItems?.filter { expected.contains($0) } == expected }

    let restored = makeBrowserStateModel(environment: environment, store: store)
    await restored.start()
    #expect(restored.selection.activeID == items[1].id)
    #expect(restored.selection == model.selection)
    #expect(restored.selection.count >= 3)
}

@MainActor
@Test func onlySelectedPhotosThatAreStillTheSameAreRestored() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let items = try ["a.jpg", "b.jpg", "c.jpg"].map { try #require(library.itemsByName[$0]) }
    var state = savedState(library: library, folderID: library.photos.id, selectedItemID: 88_888)
    state.otherSelectedItems = [
        SavedSelectedItem(id: items[0].id, canonicalKey: "library/photos/another.jpg"),
        SavedSelectedItem(id: items[2].id, canonicalKey: items[2].path.canonicalKey),
        SavedSelectedItem(id: 99_999, canonicalKey: nil),
    ]
    let model = makeBrowserStateModel(environment: library.environment, store: .ephemeral(initial: state))
    await model.start()
    #expect(model.selection == MediaSelection(items[2].id))
}

@MainActor
@Test func aVeryLargeSelectionIsRememberedAsItsActivePhoto() async throws {
    let limit = PersistedBrowserState.selectionLimit
    let folder = try await LargeFolder(names: (0...limit).map { String(format: "%04d.jpg", $0) })
    defer { folder.remove() }
    let store = BrowserStateStore.ephemeral()
    let environment = folder.environment
    let model = makeBrowserStateModel(environment: environment, store: store)
    await model.start()
    await model.selectFolder(folder.photos.id)
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[7])
    model.selectAllItems(activating: nil)
    #expect(model.selection.count == limit + 1)
    model.flushBrowserStateSave()
    #expect(store.load()?.selectedItemID == ids[7])
    #expect(store.load()?.otherSelectedItems == nil)
    // One less is small enough.
    model.toggleItem(ids[0])
    model.flushBrowserStateSave()
    #expect(store.load()?.otherSelectedItems?.count == limit - 1)
}

private final class StateSaveRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedStates: [PersistedBrowserState] = []
    private var mainThreadFlags: [Bool] = []

    var states: [PersistedBrowserState] {
        lock.lock()
        defer { lock.unlock() }
        return storedStates
    }

    var mainFlags: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return mainThreadFlags
    }

    func record(_ state: PersistedBrowserState) {
        lock.lock()
        storedStates.append(state)
        mainThreadFlags.append(Thread.isMainThread)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        storedStates.removeAll()
        mainThreadFlags.removeAll()
        lock.unlock()
    }
}

@MainActor
@Test func scrollChangesAreDebouncedIntoOneOffMainSave() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let recorder = StateSaveRecorder()
    let store = BrowserStateStore(
        load: { nil },
        save: { state in recorder.record(state) }
    )
    let model = makeBrowserStateModel(
        environment: library.environment,
        store: store,
        delay: .milliseconds(60)
    )
    await model.start()
    #expect(recorder.states.isEmpty)

    let a = try #require(library.itemsByName["a.jpg"])
    let b = try #require(library.itemsByName["b.jpg"])
    let anchors = (0..<5).map { index in
        let item = index.isMultiple(of: 2) ? a : b
        return BrowserScrollAnchor(
            itemID: item.id,
            itemCanonicalKey: item.path.canonicalKey,
            offsetX: 0,
            offsetY: Double(index * 3)
        )
    }
    for anchor in anchors {
        model.recordScrollAnchor(anchor, for: .grid)
    }
    let last = try #require(anchors.last)
    await waitUntil { recorder.states.contains { $0.gridScroll == last } }

    // A save for an earlier anchor would be due before the one for this anchor.
    let next = BrowserScrollAnchor(
        itemID: a.id, itemCanonicalKey: a.path.canonicalKey, offsetX: 0, offsetY: 99
    )
    model.recordScrollAnchor(next, for: .grid)
    await waitUntil { recorder.states.contains { $0.gridScroll == next } }
    #expect(recorder.states.map(\.gridScroll) == [last, next])
    #expect(recorder.mainFlags == [false, false])
}

@MainActor
@Test func corruptMismatchedOrMissingSavedStateFallsBackSilently() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let anchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 12
    )

    // Corrupt stored defaults.
    let suite = "chidori.browser-restore.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data("corrupt".utf8), forKey: BrowserStateStore.defaultsKey)
    let corruptModel = makeBrowserStateModel(
        environment: library.environment,
        store: BrowserStateStore(defaults: defaults)
    )
    await corruptModel.start()
    #expect(corruptModel.selectedFolderID == library.root.id)
    #expect(corruptModel.selectedItemID == nil)
    #expect(corruptModel.gridScrollRestore == nil)
    #expect(corruptModel.browserError == nil)

    // Saved for a different catalog volume.
    let mismatchedStore = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: anchor,
        volumeIdentityKey: "elsewhere/other"
    ))
    let mismatchedModel = makeBrowserStateModel(
        environment: library.environment,
        store: mismatchedStore
    )
    await mismatchedModel.start()
    #expect(mismatchedModel.selectedFolderID == library.root.id)
    #expect(mismatchedModel.selectedItemID == nil)
    #expect(mismatchedModel.gridScrollRestore == nil)
    #expect(mismatchedModel.browserError == nil)

    // Saved folder no longer exists.
    let missingFolderStore = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: 99_999,
        folderCanonicalKey: "library/missing",
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: anchor
    ))
    let missingFolderModel = makeBrowserStateModel(
        environment: library.environment,
        store: missingFolderStore
    )
    await missingFolderModel.start()
    #expect(missingFolderModel.selectedFolderID == library.root.id)
    #expect(missingFolderModel.selectedItemID == nil)
    #expect(missingFolderModel.gridScrollRestore == nil)
    #expect(missingFolderModel.browserError == nil)
}

@MainActor
@Test func missingItemAndAnchorDropOnlyInvalidPieces() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let a = try #require(library.itemsByName["a.jpg"])
    let missingAnchor = BrowserScrollAnchor(
        itemID: 99_999,
        itemCanonicalKey: "library/photos/missing.jpg",
        offsetX: 0,
        offsetY: 8
    )
    let filmstripAnchor = BrowserScrollAnchor(
        itemID: a.id,
        itemCanonicalKey: a.path.canonicalKey,
        offsetX: 4,
        offsetY: 0
    )
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: 88_888,
        selectedItemCanonicalKey: "library/photos/missing.jpg",
        gridScroll: missingAnchor,
        filmstripScroll: filmstripAnchor
    ))
    let model = makeBrowserStateModel(environment: library.environment, store: store)
    await model.start()
    #expect(model.selectedFolderID == library.photos.id)
    #expect(model.selectedItemID == nil)
    #expect(model.gridScrollRestore == nil)
    #expect(model.filmstripScrollRestore?.anchor == filmstripAnchor)
    #expect(model.browserError == nil)
}


@MainActor
@Test func savedStateRestoresWithoutBlockingWhenVolumeIsUnmounted() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let anchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 16
    )
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: anchor
    ))
    let unmountedEnvironment = try makeTestEnvironment(
        databaseURL: library.directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem([:]),
        decoder: BrowserStateDecoder(),
        mountResolver: FakeMountResolver(path: nil)
    )
    let model = makeBrowserStateModel(environment: unmountedEnvironment, store: store)
    await model.start()
    #expect(model.selectedFolderID == library.photos.id)
    #expect(model.selectedItemID == b.id)
    #expect(model.gridScrollRestore?.anchor == anchor)
    #expect(model.browserError == nil)
}

private final class FailingRootStore: CatalogStore, @unchecked Sendable {
    let base: any CatalogStore

    init(base: any CatalogStore) {
        self.base = base
    }

    var fails = true

    func rootFolder() throws -> RootFolder? {
        guard !fails else { throw CatalogError.storageFailure }
        return try base.rootFolder()
    }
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
        try base.mediaItems(ids: ids)
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

private final class FailFirstMediaItemsStore: CatalogStore, @unchecked Sendable {
    let base: any CatalogStore
    private let lock = NSLock()
    private var shouldFail = true

    init(base: any CatalogStore) {
        self.base = base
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
    var alwaysFail = false
    var error = CatalogError.storageFailure

    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        lock.lock()
        let fail = alwaysFail || shouldFail
        shouldFail = false
        lock.unlock()
        if fail {
            throw error
        }
        return try base.mediaItems(ids: ids)
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

private func copyStateEnvironment(
    _ environment: AppEnvironment,
    catalogStore: (any CatalogStore)? = nil,
    getLibrarySnapshot: GetLibrarySnapshot? = nil,
    getLibraryFolders: GetLibraryFolders? = nil,
    getFolderContentsPage: GetFolderContentsPage? = nil,
    getMediaItems: GetMediaItems? = nil
) -> AppEnvironment {
    AppEnvironment(
        catalogStore: catalogStore ?? environment.catalogStore,
        folderLocationResolver: environment.folderLocationResolver,
        addRootFolder: environment.addRootFolder,
        chooseIndexScope: environment.chooseIndexScope,
        chooseIndexSubtrees: environment.chooseIndexSubtrees,
        getIndexCoverage: environment.getIndexCoverage,
        getVolumeStatus: environment.getVolumeStatus,
        getLibrarySnapshot: getLibrarySnapshot ?? environment.getLibrarySnapshot,
        getLibraryFolders: getLibraryFolders ?? environment.getLibraryFolders,
        listSubfolders: environment.listSubfolders,
        getFolderContents: environment.getFolderContents,
        getFolderContentsPage: getFolderContentsPage ?? environment.getFolderContentsPage,
        getMediaItems: getMediaItems ?? environment.getMediaItems,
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
@Test func catalogRebuildMatchesFolderByCanonicalPathAndValidatesItemIdentity() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let anchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 10
    )

    // A rebuilt catalog can reuse row IDs for a different folder; the saved
    // canonical path still resolves to the right folder and the canonical
    // item key matches its item.
    let rebuiltStore = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.root.id,
        folderCanonicalKey: library.photos.path.canonicalKey,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: anchor
    ))
    let rebuiltModel = makeBrowserStateModel(environment: library.environment, store: rebuiltStore)
    await rebuiltModel.start()
    #expect(rebuiltModel.selectedFolderID == library.photos.id)
    #expect(rebuiltModel.selectedItemID == b.id)
    #expect(rebuiltModel.gridScrollRestore?.anchor == anchor)
    #expect(rebuiltModel.browserError == nil)

    // A reused row ID with a mismatched canonical item key is dropped.
    let mismatchedItemStore = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: "library/photos/wrong.jpg",
        gridScroll: BrowserScrollAnchor(
            itemID: b.id,
            itemCanonicalKey: "library/photos/wrong.jpg",
            offsetX: 0,
            offsetY: 10
        )
    ))
    let mismatchedModel = makeBrowserStateModel(
        environment: library.environment,
        store: mismatchedItemStore
    )
    await mismatchedModel.start()
    #expect(mismatchedModel.selectedFolderID == library.photos.id)
    #expect(mismatchedModel.selectedItemID == nil)
    #expect(mismatchedModel.gridScrollRestore == nil)
    #expect(mismatchedModel.browserError == nil)
}

@MainActor
@Test func relaunchReadsTheFolderListOnceAndRestoresAFolderWithANewID() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let a = try #require(library.itemsByName["a.jpg"])
    let b = try #require(library.itemsByName["b.jpg"])
    let gridAnchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 24
    )
    let filmstripAnchor = BrowserScrollAnchor(
        itemID: a.id,
        itemCanonicalKey: a.path.canonicalKey,
        offsetX: 6,
        offsetY: 0
    )
    // The second ID now belongs to another folder, as after a catalog rebuild.
    for savedFolderID in [library.photos.id, library.root.id] {
        let store = BrowserStateStore.ephemeral(initial: savedState(
            library: library,
            folderID: savedFolderID,
            selectedItemID: b.id,
            selectedItemCanonicalKey: b.path.canonicalKey,
            gridScroll: gridAnchor,
            filmstripScroll: filmstripAnchor
        ))
        let probe = BrowserReadProbe(base: library.environment.catalogStore)
        let environment = copyStateEnvironment(
            library.environment,
            getLibraryFolders: GetLibraryFolders(store: probe)
        )
        let model = makeBrowserStateModel(environment: environment, store: store)

        await model.start()

        #expect(probe.folderListReads == 1)
        #expect(model.selectedFolderID == library.photos.id)
        #expect(model.folderContents?.folder?.id == library.photos.id)
        #expect(model.selectedItemID == b.id)
        #expect(model.gridScrollRestore?.anchor == gridAnchor)
        #expect(model.filmstripScrollRestore?.anchor == filmstripAnchor)
        #expect(model.browserError == nil)
    }
}

@MainActor
@Test func relaunchForgetsAPlaceThatIsGoneAndShowsTheRootAfterOneRead() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let photosID = library.photos.id
    let gonePlaces = [
        savedState(library: library, folderID: photosID, folderCanonicalKey: "library/missing"),
        savedState(library: library, folderID: photosID, volumeIdentityKey: "elsewhere/other"),
        savedState(library: library, folderID: photosID, rootCanonicalKey: "other"),
    ]
    for saved in gonePlaces {
        let store = BrowserStateStore.ephemeral(initial: saved)
        let probe = BrowserReadProbe(base: library.environment.catalogStore)
        let environment = copyStateEnvironment(
            library.environment,
            getLibraryFolders: GetLibraryFolders(store: probe)
        )
        let model = makeBrowserStateModel(environment: environment, store: store)

        await model.start()

        #expect(probe.folderListReads == 1)
        #expect(model.selectedFolderID == library.root.id)
        #expect(model.folderContents?.folder?.id == library.root.id)
        #expect(model.browserError == nil)
        #expect(store.load() == nil)
    }
}

@MainActor
@Test func relaunchWithoutARootFolderKeepsTheSavedPlace() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let saved = savedState(library: library, folderID: library.photos.id)
    let store = BrowserStateStore.ephemeral(initial: saved)
    let emptyEnvironment = try makeTestEnvironment(
        databaseURL: library.directory.appendingPathComponent("Empty/catalog.sqlite")
    )
    let model = makeBrowserStateModel(environment: emptyEnvironment, store: store)

    await model.start()

    #expect(model.selectedFolderID == nil)
    #expect(model.browserError == nil)
    #expect(store.load() == saved)
}

@MainActor
@Test func transientLibraryLoadFailurePreservesSavedState() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let saved = savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey
    )
    let store = BrowserStateStore.ephemeral(initial: saved)
    let failingRoot = FailingRootStore(base: library.environment.catalogStore)
    let failingEnvironment = copyStateEnvironment(
        library.environment,
        catalogStore: failingRoot,
        getLibrarySnapshot: GetLibrarySnapshot(
            store: failingRoot,
            mountResolver: FakeMountResolver(path: "/Volumes/Test")
        )
    )
    let model = makeBrowserStateModel(environment: failingEnvironment, store: store)
    await model.start()
    #expect(store.load() == saved)
    #expect(model.browserError == nil)

    // The next load that works goes there.
    failingRoot.fails = false
    await model.refreshLibrary()
    #expect(model.folderContents?.folder?.id == library.photos.id)
    #expect(model.selectedItemID == b.id)
}

/// Opens chidori in a folder where a photo was selected. The first read of its photos fails.
/// - Parameter folder: Nil for Photos, where b.jpg was selected.
@MainActor
private func launchWithUnreadableFolder(
    _ library: BrowserStateLibrary, _ error: CatalogError, in folder: Folder? = nil
) async throws -> (model: AppModel, environment: AppEnvironment, store: BrowserStateStore, saved: PersistedBrowserState) {
    let folder = folder ?? library.photos
    let photo = try #require(folder.id == library.photos.id
        ? library.itemsByName["b.jpg"]
        : try library.environment.catalogStore.mediaItems(inFolder: folder.id).first)
    let saved = savedState(
        library: library,
        folderID: folder.id,
        folderCanonicalKey: folder.path.canonicalKey,
        selectedItemID: photo.id,
        selectedItemCanonicalKey: photo.path.canonicalKey
    )
    let store = BrowserStateStore.ephemeral(initial: saved)
    let failFirst = FailFirstMediaItemsStore(base: library.environment.catalogStore)
    failFirst.error = error
    let environment = copyStateEnvironment(
        library.environment,
        getFolderContentsPage: GetFolderContentsPage(store: failFirst, pageSize: 512)
    )
    let model = makeBrowserStateModel(environment: environment, store: store)
    await model.start()
    return (model, environment, store, saved)
}

@MainActor
@Test func savedFolderThatCannotBeReadIsThereWhenITryAgain() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let (model, environment, store, saved) = try await launchWithUnreadableFolder(library, .storageFailure)
    #expect(model.browserError == .loadFailed)
    #expect(model.folderContents == nil)
    // Neither quitting nor another look at the library forgets the place.
    model.flushBrowserStateSave()
    await model.loadLibrary(using: environment)
    #expect(store.load() == saved)

    // What the button Try Again does.
    await model.loadFailedFolderAgain()
    #expect(model.browserError == nil)
    #expect(model.folderContents?.folder?.id == library.photos.id)
    #expect(model.selectedItemID == saved.selectedItemID)
    #expect(store.load()?.folderID == library.photos.id)
}

/// Try Again isn't the only way back. Expanding a folder in the tree reads the folder list
/// again, for example.
@MainActor
@Test func savedFolderThatALaterLoadCanReadIsThereWithoutTheMessage() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let (model, environment, _, saved) = try await launchWithUnreadableFolder(library, .storageFailure)
    #expect(model.browserError == .loadFailed)

    await model.loadLibrary(using: environment, refreshing: .folderList)
    #expect(model.folderContents?.folder?.id == library.photos.id)
    #expect(model.selectedItemID == saved.selectedItemID)
    #expect(model.browserError == nil)
}

/// The folder I click is gone, so chidori opens the root folder, which is also the saved one.
@MainActor
@Test func messageAboutAnotherFolderStaysWhenTheSavedFolderIsThere() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let (model, _, _, saved) = try await launchWithUnreadableFolder(
        library, .storageFailure, in: library.root)
    #expect(model.browserError == .loadFailed)
    // The folder list is only read again if something about the library changed.
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try writer.markFolderMissing(folderID: library.photos.id)

    let goneID: Int64 = 999
    await model.selectFolder(goneID)
    #expect(model.folderContents?.folder?.id == library.root.id)
    #expect(model.selectedItemID == saved.selectedItemID)
    #expect(model.browserError == .folderNotFound)
}

@MainActor
@Test func savedFolderThatIsGoneWhenItIsReadOpensTheRootFolder() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let (model, _, store, _) = try await launchWithUnreadableFolder(
        library, .folderNotFound(library.photos.id))
    #expect(model.selectedFolderID == library.root.id)
    #expect(model.folderContents?.folder?.id == library.root.id)
    #expect(model.browserError == nil)
    #expect(store.load() == nil)
}

@MainActor
@Test func flushBrowserStateSaveWritesPendingStateImmediately() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let rootItem = try #require(
        try library.environment.catalogStore.mediaItems(inFolder: library.root.id).first
    )
    let store = BrowserStateStore.ephemeral()
    let model = makeBrowserStateModel(
        environment: library.environment,
        store: store,
        delay: .seconds(3_600)
    )
    await model.start()
    let anchor = BrowserScrollAnchor(
        itemID: rootItem.id,
        itemCanonicalKey: rootItem.path.canonicalKey,
        offsetX: 0,
        offsetY: 12
    )
    model.recordScrollAnchor(anchor, for: .grid)
    #expect(store.load() == nil)
    model.flushBrowserStateSave()
    let saved = try #require(store.load())
    #expect(saved.folderID == library.root.id)
    #expect(saved.gridScroll == anchor)
}

@MainActor
@Test func consumingRestoredScrollTokensClearsThemPerLayout() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let a = try #require(library.itemsByName["a.jpg"])
    let b = try #require(library.itemsByName["b.jpg"])
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: BrowserScrollAnchor(
            itemID: b.id,
            itemCanonicalKey: b.path.canonicalKey,
            offsetX: 0,
            offsetY: 20
        ),
        filmstripScroll: BrowserScrollAnchor(
            itemID: a.id,
            itemCanonicalKey: a.path.canonicalKey,
            offsetX: 4,
            offsetY: 0
        )
    ))
    let model = makeBrowserStateModel(environment: library.environment, store: store)
    await model.start()
    let gridToken = try #require(model.gridScrollRestore?.token)
    let filmToken = try #require(model.filmstripScrollRestore?.token)
    model.consumeScrollRestore(token: gridToken, for: .grid)
    #expect(model.gridScrollRestore == nil)
    #expect(model.filmstripScrollRestore != nil)
    model.consumeScrollRestore(token: filmToken, for: .filmstrip)
    #expect(model.filmstripScrollRestore == nil)
}


@MainActor
@Test func transientItemReadFailureDuringRestorePreservesSavedState() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let anchor = BrowserScrollAnchor(
        itemID: b.id,
        itemCanonicalKey: b.path.canonicalKey,
        offsetX: 0,
        offsetY: 14
    )
    let saved = savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
        selectedItemCanonicalKey: b.path.canonicalKey,
        gridScroll: anchor
    )
    let store = BrowserStateStore.ephemeral(initial: saved)
    let failingItems = FailFirstMediaItemsStore(base: library.environment.catalogStore)
    failingItems.alwaysFail = true
    let environment = copyStateEnvironment(
        library.environment,
        getMediaItems: GetMediaItems(store: failingItems)
    )
    let model = makeBrowserStateModel(environment: environment, store: store)
    await model.start()
    #expect(model.selectedFolderID == library.photos.id)
    #expect(model.browserError == nil)
    #expect(store.load() == saved)
}

@Test func browserStateWriterIgnoresOlderGenerations() {
    let store = BrowserStateStore.ephemeral()
    let writer = BrowserStateWriter(store: store)
    let older = PersistedBrowserState(
        volumeIdentityKey: "nas.local/photos",
        rootCanonicalKey: "library",
        folderID: 1,
        folderCanonicalKey: "library",
        selectedItemID: 1,
        selectedItemCanonicalKey: "library/a.jpg",
        gridScroll: nil,
        filmstripScroll: nil
    )
    let newer = PersistedBrowserState(
        volumeIdentityKey: "nas.local/photos",
        rootCanonicalKey: "library",
        folderID: 1,
        folderCanonicalKey: "library",
        selectedItemID: 2,
        selectedItemCanonicalKey: "library/b.jpg",
        gridScroll: nil,
        filmstripScroll: nil
    )
    writer.flush(newer, generation: 5)
    writer.flush(older, generation: 4)
    #expect(store.load() == newer)
    writer.flush(older, generation: 5)
    #expect(store.load() == older)
}
