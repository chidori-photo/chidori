// Covers features/browsing/media-item-actions.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriApp

private struct PhotoVideoTestDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        try VideoMetadata(captureDate: 100, width: 10, height: 20, durationMilliseconds: 1_000, codec: "h264")
    }
}

private final class RecordingActionFileProbe: MediaItemFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let present: Bool
    private var calls = 0

    init(present: Bool) {
        self.present = present
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func isPresent(atPath path: String) throws -> Bool {
        lock.lock()
        calls += 1
        lock.unlock()
        return present
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        try isPresent(atPath: path)
    }
}

@MainActor
private final class SuspendingActionPerformer: MediaItemActionPerforming {
    private(set) var startedCount = 0
    private(set) var completedCount = 0
    private var continuation: CheckedContinuation<Void, Error>?

    func perform(_ target: ResolvedMediaItemAction) async throws {
        try await suspend()
    }

    func revealFolder(atPath path: String) async throws {
        try await suspend()
    }

    private func suspend() async throws {
        startedCount += 1
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
        }
        completedCount += 1
    }

    func resume(throwing error: Error? = nil) {
        let continuation = continuation
        self.continuation = nil
        if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}

private struct ActionLibrary {
    let environment: AppEnvironment
    let model: AppModel
    let photo: MediaItem
    let video: MediaItem
    let unsupported: MediaItem
    let directory: URL
}

@MainActor
private func makeActionLibrary(
    fileProbe: any MediaItemFileProbing = AlwaysPresentMediaFileProbe(),
    performer: any MediaItemActionPerforming = FakeMediaItemActionPerformer(),
    mountResolver: any VolumeMountResolver = FakeMountResolver(path: "/Volumes/Test")
) async throws -> ActionLibrary {
    let directory = try makeTemporaryDirectory()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "clip.mkv", kind: .regularFile, fileSize: 200, modifiedAt: 1_000),
            FileEntry(name: "notes.xyz", kind: .regularFile, fileSize: 50, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: PhotoVideoTestDecoder(),
        mountResolver: mountResolver,
        mediaItemFileProbe: fileProbe,
        mediaItemActionPerformer: performer
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let items = try environment.catalogStore.mediaItems(inFolder: 1)
    let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(1)
    return ActionLibrary(
        environment: environment,
        model: model,
        photo: try #require(byName["a.jpg"]),
        video: try #require(byName["clip.mkv"]),
        unsupported: try #require(byName["notes.xyz"]),
        directory: directory
    )
}

private func copyEnvironment(
    _ environment: AppEnvironment,
    resolveMediaItemAction: ResolveMediaItemAction? = nil,
    performer: any MediaItemActionPerforming? = nil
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
        getMediaItems: environment.getMediaItems,
        setFolderColorLabel: environment.setFolderColorLabel,
        undoableChanges: environment.undoableChanges,
        photoKeywords: environment.photoKeywords,
        filterMediaItems: environment.filterMediaItems,
        shuffle: environment.shuffle,
        resolveMediaItemAction: resolveMediaItemAction ?? environment.resolveMediaItemAction,
        mediaItemActionPerformer: performer ?? environment.mediaItemActionPerformer,
        indexer: environment.indexer,
        thumbnailService: environment.thumbnailService,
        thumbnailRequestBuilder: environment.thumbnailRequestBuilder,
        thumbnailDecoding: environment.thumbnailDecoding,
        largePhotos: environment.largePhotos
    )
}

@MainActor
@Test func mediaItemActionMessagesArePlainAndSpecific() {
    let messages: [MediaItemActionError: String] = [
        .itemNotFound(1): "That media item is no longer in the catalog.",
        .itemMoved: "That photo or video has moved or changed. Check it and try again.",
        .itemMissing: "This media item is marked missing. Choose Check Folder for Changes to look for it again.",
        .unsupportedAction(.photo): "This action isn't available for this kind of item.",
        .volumeUnavailable: "The volume isn't mounted. Mount it in Finder, then try again.",
        .fileNotFound: "This file isn't available at its cataloged location. Choose Check Folder for Changes, or check that the volume is mounted.",
        .folderNotFound: "This folder is no longer where it was. Choose Check for Changes, or check that the volume is mounted.",
        .playerUnavailable: "No video player is available. Install a video player or choose a default app for this file, then try again.",
        .actionFailed: "Couldn't open this item. Try again.",
        .timedOut: "The NAS doesn't answer. Try again later.",
    ]
    for (error, expected) in messages {
        #expect(AppModel.mediaActionMessage(for: error) == expected)
    }
}

@MainActor
@Test func appModelPerformsActionsWithResolvedTargetsOffTheMainActor() async throws {
    let probe = RecordingActionFileProbe(present: true)
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let store = BrowserReadProbe(base: library.environment.catalogStore)
    let model = await makeModel(in: library, resolver: ResolveMediaItemAction(
        store: store,
        mountResolver: FakeMountResolver(path: "/Volumes/Test"),
        fileProbe: probe
    ))
    // The lookups on the NAS have threads of their own. The catalog is read by
    // whoever runs the rest.
    let readsOnMainThread = Mutex<[Bool]>([])
    store.afterNextItemsRead {
        readsOnMainThread.withLock { $0.append(Thread.isMainThread) }
    }

    model.selectItem(library.photo.id)
    #expect(model.canPerformMediaItemAction(.revealInFinder))
    #expect(!model.canPerformMediaItemAction(.openVideoExternally))

    model.selectItem(library.video.id)
    #expect(model.canPerformMediaItemAction(.openVideoExternally))

    model.selectItem(library.unsupported.id)
    #expect(model.canPerformMediaItemAction(.revealInFinder))
    #expect(!model.canPerformMediaItemAction(.openVideoExternally))

    model.selectItem(library.photo.id)
    await model.performMediaItemAction(.revealInFinder)
    #expect(model.mediaActionError == nil)
    #expect(!model.isPerformingMediaItemAction)
    #expect(performer.performed.count == 1)
    let target = try #require(performer.performed.first)
    #expect(target.action == .revealInFinder)
    #expect(target.item.id == library.photo.id)
    #expect(target.absolutePath == "/Volumes/Test/Library/a.jpg")
    #expect(readsOnMainThread.withLock { $0 } == [false])
    #expect(probe.callCount == 1)

    model.selectItem(library.video.id)
    await model.performMediaItemAction(.openVideoExternally)
    #expect(performer.performed.last?.action == .openVideoExternally)
    #expect(performer.performed.last?.absolutePath == "/Volumes/Test/Library/clip.mkv")
    #expect(model.mediaActionError == nil)
}

@MainActor
@Test func appModelReportsTypedActionErrorsAndAnnouncesRepeatedFailures() async throws {
    let probe = RecordingActionFileProbe(present: true)
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(fileProbe: probe, performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let model = library.model

    model.selectItem(library.video.id)
    performer.error = .playerUnavailable
    await model.performMediaItemAction(.openVideoExternally)
    #expect(model.mediaActionError == .playerUnavailable)
    #expect(model.mediaActionErrorSequence == 1)
    #expect(model.mediaActionErrorItemName == library.video.displayName)
    #expect(performer.performed.count == 1)

    await model.performMediaItemAction(.openVideoExternally)
    #expect(model.mediaActionError == .playerUnavailable)
    #expect(model.mediaActionErrorSequence == 2)

    // Incompatible action fails before the performer is invoked.
    model.selectItem(library.photo.id)
    await model.performMediaItemAction(.openVideoExternally)
    #expect(model.mediaActionError == .unsupportedAction(.photo))
    #expect(model.mediaActionErrorSequence == 3)
    #expect(performer.performed.count == 2)
    #expect(!model.isPerformingMediaItemAction)

    // Missing file from the file probe.
    let missingProbe = RecordingActionFileProbe(present: false)
    let missingEnv = copyEnvironment(
        library.environment,
        resolveMediaItemAction: ResolveMediaItemAction(
            store: library.environment.catalogStore,
            mountResolver: FakeMountResolver(path: "/Volumes/Test"),
            fileProbe: missingProbe
        )
    )
    let missingModel = AppModel(openEnvironment: { missingEnv })
    await missingModel.start()
    await missingModel.selectFolder(1)
    missingModel.selectItem(library.photo.id)
    await missingModel.performMediaItemAction(.revealInFinder)
    #expect(missingModel.mediaActionError == .fileNotFound)

    // Unmounted volume.
    let unmountedEnv = copyEnvironment(
        library.environment,
        resolveMediaItemAction: ResolveMediaItemAction(
            store: library.environment.catalogStore,
            mountResolver: FakeMountResolver(path: nil),
            fileProbe: RecordingActionFileProbe(present: true)
        )
    )
    let unmountedModel = AppModel(openEnvironment: { unmountedEnv })
    await unmountedModel.start()
    await unmountedModel.selectFolder(1)
    unmountedModel.selectItem(library.photo.id)
    await unmountedModel.performMediaItemAction(.revealInFinder)
    #expect(unmountedModel.mediaActionError == .volumeUnavailable)
}


@MainActor
@Test func mediaActionErrorClearsOnRefreshFolderSelectionAndSuccess() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let model = library.model

    model.selectItem(library.photo.id)
    performer.error = .fileNotFound
    await model.performMediaItemAction(.revealInFinder)
    #expect(model.mediaActionError == .fileNotFound)

    await model.refreshLibrary()
    #expect(model.mediaActionError == nil)

    model.selectItem(library.photo.id)
    await model.performMediaItemAction(.revealInFinder)
    #expect(model.mediaActionError == .fileNotFound)

    await model.selectFolder(1)
    #expect(model.mediaActionError == nil)

    model.selectItem(library.photo.id)
    performer.error = nil
    await model.performMediaItemAction(.revealInFinder)
    #expect(model.mediaActionError == nil)
}

@MainActor
@Test func mediaActionBusyGuardIgnoresSecondCallAndDropsStaleFailures() async throws {
    let performer = SuspendingActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let model = library.model
    model.selectItem(library.photo.id)

    let first = Task {
        await model.performMediaItemAction(.revealInFinder, of: library.photo)
    }
    await waitUntil { performer.startedCount == 1 }
    #expect(model.isPerformingMediaItemAction)

    // A second call while the first is suspended must be ignored. If it isn't, it
    // would wait for `resume` like the first, so the test doesn't wait for it.
    var isSecondOver = false
    Task {
        await model.performMediaItemAction(.revealInFinder, of: library.photo)
        isSecondOver = true
    }
    await waitUntil { isSecondOver || performer.startedCount == 2 }
    try #require(performer.startedCount == 1)

    performer.resume()
    await first.value
    #expect(performer.completedCount == 1)
    #expect(!model.isPerformingMediaItemAction)
    #expect(model.mediaActionError == nil)

    // A failure arriving after the selection changed is dropped.
    let second = Task {
        await model.performMediaItemAction(.revealInFinder, of: library.photo)
    }
    await waitUntil { performer.startedCount == 2 }
    model.selectItem(library.video.id)
    performer.resume(throwing: MediaItemActionError.fileNotFound)
    await second.value
    #expect(model.mediaActionError == nil)
    #expect(model.selectedItemID == library.video.id)
}

/// A model with the library's video selected, which finds files with `resolver`.
@MainActor
private func makeModel(
    in library: ActionLibrary,
    resolver: ResolveMediaItemAction
) async -> AppModel {
    let environment = copyEnvironment(library.environment, resolveMediaItemAction: resolver)
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(1)
    model.selectItem(library.video.id)
    return model
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: MediaItemBrowserAction.allCases)
func commandsWorkAgainAfterAVolumeLookupThatNeverEnds(action: MediaItemBrowserAction) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let volumes = StallingLookup()
    defer { volumes.end() }
    let timeLimit = ActionTimeLimit()
    let model = await makeModel(in: library, resolver: ResolveMediaItemAction(
        store: library.environment.catalogStore,
        mountResolver: volumes,
        fileProbe: AlwaysPresentMediaFileProbe(),
        reader: NASReader(timeLimit: .never),
        lookup: MountPathLookup(after: { timeLimit.schedule($1) })
    ))

    let first = Task { await model.performMediaItemAction(action) }
    await waitUntil { volumes.hasStarted && timeLimit.isRunning }
    #expect(!model.canPerformMediaItemAction(action))
    timeLimit.pass()
    await first.value
    #expect(model.mediaActionError == .timedOut)
    #expect(performer.performed.isEmpty)
    #expect(model.canPerformMediaItemAction(action))

    volumes.end()
    await model.performMediaItemAction(action)
    #expect(model.mediaActionError == nil)
    #expect(performer.performed.map(\.action) == [action])
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: MediaItemBrowserAction.allCases)
func commandsWorkAgainAfterAFileLookupThatNeverEnds(action: MediaItemBrowserAction) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let timeLimit = ActionTimeLimit()
    let model = await makeModel(in: library, resolver: ResolveMediaItemAction(
        store: library.environment.catalogStore,
        mountResolver: FakeMountResolver(path: "/Volumes/Test"),
        fileProbe: files,
        reader: NASReader(maxReads: 1, maxThreads: 4) { timeLimit.schedule($0) },
        lookup: MountPathLookup(after: { _, _ in })
    ))

    let first = Task { await model.performMediaItemAction(action) }
    await waitUntil { files.hasStarted }
    #expect(!model.canPerformMediaItemAction(action))
    // The time limit starts before the lookup does.
    try #require(timeLimit.isRunning)
    timeLimit.pass()
    await first.value
    #expect(model.mediaActionError == .timedOut)
    #expect(performer.performed.isEmpty)

    // The first lookup still hasn't ended.
    #expect(model.canPerformMediaItemAction(action))
    await model.performMediaItemAction(action)
    #expect(model.mediaActionError == nil)
    #expect(performer.performed.map(\.action) == [action])
}

/// Commands without a time limit, so that only what the user does can end one.
@MainActor
private func makeModelWithoutTimeLimit(
    in library: ActionLibrary,
    volumes: any VolumeMountResolver = FakeMountResolver(path: "/Volumes/Test"),
    files: any MediaItemFileProbing = AlwaysPresentMediaFileProbe()
) async -> AppModel {
    await makeModel(in: library, resolver: ResolveMediaItemAction(
        store: library.environment.catalogStore,
        mountResolver: volumes,
        fileProbe: files,
        reader: NASReader(maxReads: 1, maxThreads: 4, timeLimit: .never),
        lookup: MountPathLookup(after: { _, _ in })
    ))
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: MediaItemBrowserAction.allCases)
func lateAnswerDoesNothingForAPhotoTheUserHasLeft(action: MediaItemBrowserAction) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let volumes = StallingLookup()
    defer { volumes.end() }
    let model = await makeModelWithoutTimeLimit(in: library, volumes: volumes)

    let command = Task { await model.performMediaItemAction(action) }
    await waitUntil { volumes.hasStarted }
    model.selectItem(library.photo.id)
    volumes.end()
    await command.value
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionError == nil)
}

@MainActor
@Test(.timeLimit(.minutes(4)))
func waitingCommandDoesNotBlockTheNextPhoto() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)

    let old = Task { await model.performMediaItemAction(.openVideoExternally) }
    await waitUntil { files.hasStarted }
    #expect(!model.canPerformMediaItemAction(.revealInFinder))
    model.selectItem(library.photo.id)
    try #require(model.canPerformMediaItemAction(.revealInFinder))

    // The old lookup is still blocked, and only one runs at a time. So this one
    // runs only because the old one was given up.
    await model.performMediaItemAction(.revealInFinder)
    #expect(performer.performed.map(\.item.id) == [library.photo.id])
    #expect(model.mediaActionError == nil)
    await old.value
    #expect(performer.performed.count == 1)
}

@MainActor
@Test(.timeLimit(.minutes(4)))
func endOfAnOldCommandLeavesTheNewOneRunning() async throws {
    let performer = SuspendingActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup(blockedCall: 2)
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)

    // The old command has found its file and is opening it.
    let old = Task { await model.performMediaItemAction(.openVideoExternally) }
    await waitUntil { performer.startedCount == 1 }
    model.selectItem(library.photo.id)
    let new = Task { await model.performMediaItemAction(.revealInFinder) }
    if model.canPerformMediaItemAction(.revealInFinder) {
        await waitUntil { files.hasStarted }
        performer.resume()
        await old.value
        #expect(!model.canPerformMediaItemAction(.revealInFinder))

        files.end()
        await waitUntil { performer.startedCount == 2 }
    } else {
        Issue.record("The old command blocks the new one")
    }
    performer.resume()
    await old.value
    await new.value
    #expect(performer.completedCount == 2)
    #expect(model.canPerformMediaItemAction(.revealInFinder))
}

/// Holds up the main thread, so that the model can't notice yet that `lookup` ended.
@MainActor
private func blockMainThread(untilEndOf lookup: Task<some Sendable, any Error>) -> Bool {
    let ended = DispatchSemaphore(value: 0)
    Task.detached {
        _ = await lookup.result
        ended.signal()
    }
    return ended.wait(timeout: .now() + 60) == .success
}

@MainActor
@Test(.timeLimit(.minutes(4)))
func answerJustBeforeTheUserGoesOnDoesNothing() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)

    let command = Task { await model.performMediaItemAction(.revealInFinder) }
    await waitUntil { files.hasStarted }
    let lookup = try #require(model.mediaActionLookup)
    files.end()
    // From here to the selection, nothing else runs on the main thread. So
    // canceling comes too late, and only the model can stop the command.
    try #require(blockMainThread(untilEndOf: lookup))
    model.selectItem(library.photo.id)
    await command.value
    #expect(performer.performed.isEmpty)
}

@MainActor
@Test(.timeLimit(.minutes(4)))
func clickOnTheSamePhotoDoesNotEndItsCommand() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)

    let command = Task { await model.performMediaItemAction(.revealInFinder) }
    await waitUntil { files.hasStarted }
    model.selectItem(library.video.id)
    #expect(!model.canPerformMediaItemAction(.revealInFinder))
    files.end()
    await command.value
    #expect(performer.performed.map(\.item.id) == [library.video.id])
}

/// What can change the selection while a command waits.
private enum SelectionChange: CaseIterable {
    case click, rescan, filter

    /// Takes one item out of the selection.
    @MainActor
    func remove(_ item: MediaItem, in model: AppModel) async throws {
        let contents = try #require(model.folderContents)
        let rest = contents.snapshot.itemIDs.filter { $0 != item.id }
        switch self {
        case .click:
            model.toggleItem(item.id)
        case .rescan:
            model.showFolderContents(FolderContents(
                folder: try #require(contents.folder),
                snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: rest),
                items: rest.compactMap { contents.loadedItems[$0] }
            ))
        case .filter:
            model.probeFilter { _, _ in Set(rest) }
            await model.filter(labels: [.red])
        }
    }
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: SelectionChange.allCases)
private func commandGoesOnWhileItsPhotoIsActive(change: SelectionChange) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)

    let command = Task { await model.performMediaItemAction(.revealInFinder) }
    await waitUntil { files.hasStarted }
    model.toggleItem(library.photo.id)
    #expect(model.isPerformingMediaItemAction, "Another photo was added")
    try await change.remove(library.photo, in: model)
    #expect(model.selection == MediaSelection(library.video.id))
    #expect(model.isPerformingMediaItemAction, "The other photo was removed")

    files.end()
    await command.value
    #expect(performer.performed.map(\.item.id) == [library.video.id])
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: SelectionChange.allCases)
private func commandEndsWhenItsPhotoIsNotActiveAnymore(change: SelectionChange) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.toggleItem(library.photo.id)

    let command = Task { await model.performMediaItemAction(.revealInFinder) }
    await waitUntil { files.hasStarted }
    try await change.remove(library.video, in: model)
    #expect(model.selection.activeID == library.photo.id)
    #expect(!model.isPerformingMediaItemAction)

    files.end()
    await command.value
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionError == nil)
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: [SelectionChange.rescan, .filter])
private func commandFromTheMenuOfAnUnselectedPhotoGoesOnWithoutTheActiveOne(change: SelectionChange) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(library.photo.id)

    let command = Task { await model.performMediaItemAction(.revealInFinder, of: library.video) }
    await waitUntil { files.hasStarted }
    try await change.remove(library.photo, in: model)
    #expect(!model.selection.contains(library.photo.id))
    #expect(model.isPerformingMediaItemAction)

    files.end()
    await command.value
    #expect(performer.performed.map(\.item.id) == [library.video.id])
}

@MainActor
@Test(.timeLimit(.minutes(4)))
func commandFromTheMenuOfAnUnselectedPhotoGoesOnWhenItIsSelected() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(library.photo.id)

    let command = Task { await model.performMediaItemAction(.revealInFinder, of: library.video) }
    await waitUntil { files.hasStarted }
    model.selectItem(library.video.id)
    #expect(model.isPerformingMediaItemAction)
    files.end()
    await command.value
    #expect(performer.performed.map(\.item.id) == [library.video.id])
}

/// Whether the photo of a command is selected, and whether the window still has its details.
private enum CommandPhoto: CaseIterable {
    case selected, unselected, unselectedAndReleased
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: [SelectionChange.rescan, .filter])
private func commandFromTheMenuOfAnUnselectedPhotoEndsWhenThatIsGone(change: SelectionChange) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(library.photo.id)

    let command = Task { await model.performMediaItemAction(.revealInFinder, of: library.video) }
    await waitUntil { files.hasStarted }
    try await change.remove(library.video, in: model)
    #expect(model.selection == MediaSelection(library.photo.id))
    #expect(!model.isPerformingMediaItemAction)

    files.end()
    await command.value
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionError == nil)
}

@MainActor
@Test(.timeLimit(.minutes(4)), arguments: CommandPhoto.allCases)
private func commandEndsWhenItsItemStandsForAnotherPhoto(photo: CommandPhoto) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(photo == .selected ? library.video.id : library.photo.id)

    let command = Task { await model.performMediaItemAction(.openVideoExternally, of: library.video) }
    await waitUntil { files.hasStarted }
    model.showReadItems([library.video])
    #expect(model.isPerformingMediaItemAction, "read again, and still the same photo")
    if photo == .unselectedAndReleased {
        model.folderContents?.loadedItems.remove(library.video.id)
    }
    model.showReadItems([try anotherPhoto(for: library.video)])
    #expect(!model.isPerformingMediaItemAction)

    files.end()
    await command.value
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionError == nil)
}

/// The app then takes the active photo out of the selection, which isn't what the user did.
@MainActor
@Test(.timeLimit(.minutes(4)))
func commandFromTheMenuOfAnUnselectedPhotoGoesOnWhenTheActiveOneIsAnotherPhoto() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(library.photo.id)

    let command = Task { await model.performMediaItemAction(.revealInFinder, of: library.video) }
    await waitUntil { files.hasStarted }
    model.showReadItems([library.photo])
    model.showReadItems([try anotherPhoto(for: library.photo)])
    #expect(model.selection.isEmpty)
    #expect(model.isPerformingMediaItemAction)

    files.end()
    await command.value
    #expect(performer.performed.map(\.item.id) == [library.video.id])
}

/// No cell shows the photo, so only the command can want to know what its item stands for.
@MainActor
@Test(.timeLimit(.minutes(4)))
func aRefreshLooksAtThePhotoOfTheCommandAgain() async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let files = StallingLookup()
    defer { files.end() }
    let model = await makeModelWithoutTimeLimit(in: library, files: files)
    model.selectItem(library.photo.id)
    let contents = try #require(model.folderContents)
    let seen = try anotherPhoto(for: library.video)
    contents.loadedItems.insert(seen)

    let command = Task { await model.performMediaItemAction(.openVideoExternally, of: seen) }
    await waitUntil { files.hasStarted }
    #expect(model.isPerformingMediaItemAction)
    model.showFolderContents(FolderContents(folder: try #require(contents.folder), snapshot: contents.snapshot, items: []))
    await waitUntil { !model.isPerformingMediaItemAction }

    files.end()
    await command.value
    #expect(performer.performed.isEmpty)
}

/// The catalog knows it already, and the window doesn't yet.
@MainActor
@Test(arguments: [true, false])
func aCommandNeverOpensTheFileOfAnotherPhoto(isSelected: Bool) async throws {
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let model = library.model
    let seen = try anotherPhoto(for: library.video)
    try #require(model.folderContents).loadedItems.insert(seen)
    model.selectItem(isSelected ? seen.id : library.photo.id)

    await model.performMediaItemAction(.openVideoExternally, of: isSelected ? nil : seen)
    #expect(performer.performed.isEmpty)
    #expect(model.mediaActionMessage
        == "“\(seen.displayName)”: That photo or video has moved or changed. Check it and try again.")
    #expect(!model.isPerformingMediaItemAction)
}
