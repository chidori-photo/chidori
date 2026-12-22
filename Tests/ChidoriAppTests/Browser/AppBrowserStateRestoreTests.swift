import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private struct BrowserStateDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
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
    selectedItemID: Int64? = nil,
    gridScroll: BrowserScrollAnchor? = nil,
    filmstripScroll: BrowserScrollAnchor? = nil,
    volumeIdentityKey: String? = nil,
    rootCanonicalKey: String? = nil
) -> PersistedBrowserState {
    PersistedBrowserState(
        volumeIdentityKey: volumeIdentityKey ?? library.identity.canonicalKey,
        rootCanonicalKey: rootCanonicalKey ?? library.root.path.canonicalKey,
        folderID: folderID,
        selectedItemID: selectedItemID,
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
    let gridAnchor = BrowserScrollAnchor(itemID: b.id, offsetX: 0, offsetY: 24)
    let filmstripAnchor = BrowserScrollAnchor(itemID: a.id, offsetX: 6, offsetY: 0)
    model.recordScrollAnchor(gridAnchor, for: .grid)
    model.recordScrollAnchor(filmstripAnchor, for: .filmstrip)

    await waitUntil(timeout: .seconds(3)) {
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
    #expect(restored.folderContents?.folder.id == library.photos.id)
    #expect(restored.selectedItemID == b.id)
    #expect(restored.gridScrollRestore?.anchor == gridAnchor)
    #expect(restored.filmstripScrollRestore?.anchor == filmstripAnchor)
    #expect(restored.browserError == nil)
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
        BrowserScrollAnchor(itemID: index.isMultiple(of: 2) ? a.id : b.id, offsetX: 0, offsetY: Double(index * 3))
    }
    for anchor in anchors {
        model.recordScrollAnchor(anchor, for: .grid)
    }
    let last = try #require(anchors.last)
    await waitUntil(timeout: .seconds(2)) { recorder.states.count == 1 }
    #expect(recorder.states.count == 1)
    #expect(recorder.states.first?.gridScroll == last)
    #expect(recorder.mainFlags == [false])

    try? await Task.sleep(for: .milliseconds(120))
    #expect(recorder.states.count == 1)
}

@MainActor
@Test func corruptMismatchedOrMissingSavedStateFallsBackSilently() async throws {
    let library = try await makeBrowserStateLibrary()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let b = try #require(library.itemsByName["b.jpg"])
    let anchor = BrowserScrollAnchor(itemID: b.id, offsetX: 0, offsetY: 12)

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
        selectedItemID: b.id,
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
    let missingAnchor = BrowserScrollAnchor(itemID: 99_999, offsetX: 0, offsetY: 8)
    let filmstripAnchor = BrowserScrollAnchor(itemID: a.id, offsetX: 4, offsetY: 0)
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: 88_888,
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
    let anchor = BrowserScrollAnchor(itemID: b.id, offsetX: 0, offsetY: 16)
    let store = BrowserStateStore.ephemeral(initial: savedState(
        library: library,
        folderID: library.photos.id,
        selectedItemID: b.id,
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
