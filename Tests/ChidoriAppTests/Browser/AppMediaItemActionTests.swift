import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private struct PhotoVideoTestDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) throws -> VideoMetadata {
        try VideoMetadata(captureDate: 100, width: 10, height: 20, durationMilliseconds: 1_000, codec: "h264")
    }
}

private final class RecordingActionFileProbe: MediaItemFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let present: Bool
    private var calls = 0
    private var onMainThread = false

    init(present: Bool) {
        self.present = present
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var ranOnMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onMainThread
    }

    func isPresent(atPath path: String) throws -> Bool {
        lock.lock()
        calls += 1
        onMainThread = onMainThread || Thread.isMainThread
        lock.unlock()
        return present
    }
}

@MainActor
private final class SuspendingActionPerformer: MediaItemActionPerforming {
    private(set) var startedCount = 0
    private(set) var completedCount = 0
    private var continuation: CheckedContinuation<Void, Error>?

    func perform(_ target: ResolvedMediaItemAction) async throws {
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
        largePhotos: environment.largePhotos
    )
}

@MainActor
@Test func mediaItemActionMessagesArePlainAndSpecific() {
    let messages: [MediaItemActionError: String] = [
        .itemNotFound(1): "That media item is no longer in the catalog.",
        .itemMissing: "This media item is marked missing. Refresh the folder to check again.",
        .unsupportedAction(.photo): "This action isn't available for this kind of item.",
        .volumeUnavailable: "The volume isn't mounted. Mount it in Finder, then try again.",
        .fileNotFound: "This file isn't available at its cataloged location. Refresh the folder or check that the volume is mounted.",
        .playerUnavailable: "No video player is available. Install a video player or choose a default app for this file, then try again.",
        .actionFailed: "Couldn't open this item. Try again.",
    ]
    for (error, expected) in messages {
        #expect(AppModel.mediaActionMessage(for: error) == expected)
    }
}

@MainActor
@Test func appModelPerformsActionsWithResolvedTargetsOffTheMainActor() async throws {
    let probe = RecordingActionFileProbe(present: true)
    let performer = FakeMediaItemActionPerformer()
    let library = try await makeActionLibrary(fileProbe: probe, performer: performer)
    defer { try? FileManager.default.removeItem(at: library.directory) }
    let model = library.model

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
    #expect(!probe.ranOnMainThread)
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
        await model.performMediaItemAction(.revealInFinder, forItemID: library.photo.id)
    }
    await waitUntil { performer.startedCount == 1 }
    #expect(model.isPerformingMediaItemAction)

    // A second call while the first is suspended must be ignored. If it isn't, it
    // would wait for `resume` like the first, so the test doesn't wait for it.
    var isSecondOver = false
    Task {
        await model.performMediaItemAction(.revealInFinder, forItemID: library.photo.id)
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
        await model.performMediaItemAction(.revealInFinder, forItemID: library.photo.id)
    }
    await waitUntil { performer.startedCount == 2 }
    model.selectItem(library.video.id)
    performer.resume(throwing: MediaItemActionError.fileNotFound)
    await second.value
    #expect(model.mediaActionError == nil)
    #expect(model.selectedItemID == library.video.id)
}
