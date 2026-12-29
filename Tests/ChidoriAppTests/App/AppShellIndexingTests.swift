// Covers features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
@Test func appModelIndexesEverythingInBackgroundAndShowsFullCoverage() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "other.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    guard case .ready(let before) = model.libraryState else {
        Issue.record("expected a root without coverage yet")
        return
    }
    #expect(before.coverage?.notIndexedFolderCount == 1)
    #expect(before.coverage?.activeJob == nil)

    await model.indexEverything()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let after) = model.libraryState else {
        Issue.record("expected a loaded snapshot after indexing")
        return
    }
    #expect(after.coverage?.indexedFolderCount == 2)
    #expect(after.coverage?.notIndexedFolderCount == 0)
    #expect(after.coverage?.activeJob == nil)
    #expect(after.coverage?.isComplete == true)
    #expect(try environment.catalogStore.folders().allSatisfy { $0.indexState == .indexed })
    #expect(!fileSystem.listedPaths.isEmpty)
    #expect(!fileSystem.listedOnMainThread)
}

@MainActor
@Test func appModelChoosesFoldersToIndexFirstWithoutWalkingTheRoot() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let folderURL = URL(fileURLWithPath: "/Volumes/Test/Library/Photos", isDirectory: true)
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            folderURL.path: .success(FolderLocation(
                volumeIdentity: identity,
                relativePath: try RelativePath("Library/Photos")
            )),
        ])
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [[folderURL]])
    let model = AppModel(
        openEnvironment: { environment },
        folderPicker: picker,
        pollInterval: .milliseconds(5)
    )
    picker.inspectBusy = { model.isChoosingIndexFolders }
    await model.start()

    await model.chooseFoldersToIndex()
    #expect(picker.multipleCallCount == 1)
    #expect(picker.sawBusyDuringPicker)
    #expect(!model.isChoosingIndexFolders)
    #expect(model.indexingError == nil)
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after scoped indexing")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 1)
    #expect(snapshot.coverage?.notIndexedFolderCount == 1)
    #expect(snapshot.coverage?.isPartial == true)
    let folders = try environment.catalogStore.folders()
    #expect(folders.first { $0.path.displayPath == "Library" }?.indexState == .notIndexed)
    #expect(folders.first { $0.path.displayPath == "Library/Photos" }?.indexState == .indexed)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library/Photos"])
}

@MainActor
@Test func appModelIndexesOnlyRemainingFoldersAndKeepsIndexedFolders() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
            FileEntry(name: "extra.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    let firstReport = try #require(try await environment.indexer.runNextJob())
    #expect(firstReport.processedFolderCount == 1)
    fileSystem.resetCalls()

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.indexRemaining()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after indexing remaining")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 2)
    #expect(snapshot.coverage?.activeJob == nil)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library"])
    let folders = try environment.catalogStore.folders()
    #expect(folders.first { $0.path.displayPath == "Library/Photos" }?.indexState == .indexed)
    #expect(folders.first { $0.path.displayPath == "Library" }?.indexState == .indexed)
}

@MainActor
@Test func appModelPausesIndexingAndResumesInterruptedJob() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reads = HeldReads()
    reads.hold()
    defer { reads.release() }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: reads.decoder
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let indexingTask = Task { await model.indexEverything() }
    await waitUntil { model.isIndexing && !fileSystem.listedPaths.isEmpty }
    #expect(model.isIndexing)
    model.cancelIndexing()
    await indexingTask.value
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 0)
    #expect(paused.coverage?.notIndexedFolderCount == 1)
    #expect(paused.coverage?.indexedFolderCount == 0)

    reads.release()
    await model.resumeIndexing()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let resumed) = model.libraryState else {
        Issue.record("expected resumed snapshot")
        return
    }
    #expect(resumed.coverage?.activeJob == nil)
    #expect(resumed.coverage?.indexedFolderCount == 1)
    #expect(resumed.coverage?.staleFolderCount == 0)
}

@MainActor
@Test func appModelReportsUnavailableVolumeAndInvalidFolderSelections() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let unmounted = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("unmounted/catalog.sqlite"),
        mountResolver: FakeMountResolver(path: nil)
    )
    try addLibraryRoot(to: unmounted)
    let unmountedModel = AppModel(openEnvironment: { unmounted }, pollInterval: .milliseconds(5))
    await unmountedModel.start()
    await unmountedModel.indexEverything()
    #expect(unmountedModel.indexingError == .volumeUnavailable)
    #expect(unmountedModel.indexingError?.userMessage.contains("Mount it in Finder") == true)
    guard case .ready(let queued) = unmountedModel.libraryState else {
        Issue.record("expected queued job snapshot after unavailable volume")
        return
    }
    #expect(queued.coverage?.activeJob?.status == .queued)

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let outsideURL = URL(fileURLWithPath: "/Volumes/Test/Elsewhere", isDirectory: true)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("outside/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            outsideURL.path: .success(FolderLocation(
                volumeIdentity: identity,
                relativePath: try RelativePath("Elsewhere")
            )),
        ])
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [[outsideURL]])
    let model = AppModel(openEnvironment: { environment }, folderPicker: picker)
    await model.start()
    await model.chooseFoldersToIndex()
    #expect(model.indexingError == .notUnderRoot)
    #expect(try environment.catalogStore.activeIndexJob() == nil)

    let cancelPicker = FakeFolderPicker(multiple: [[]])
    let cancelled = AppModel(openEnvironment: { environment }, folderPicker: cancelPicker)
    await cancelled.start()
    await cancelled.chooseFoldersToIndex()
    #expect(cancelled.indexingError == nil)
    #expect(try environment.catalogStore.activeIndexJob() == nil)

    let unmountedURL = URL(fileURLWithPath: "/Volumes/Other/Library", isDirectory: true)
    let locationFailureEnvironment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("location-failure/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            unmountedURL.path: .failure(.volumeNotMounted),
        ])
    )
    try addLibraryRoot(to: locationFailureEnvironment)
    let locationPicker = FakeFolderPicker(multiple: [[unmountedURL]])
    let locationModel = AppModel(
        openEnvironment: { locationFailureEnvironment },
        folderPicker: locationPicker
    )
    await locationModel.start()
    await locationModel.chooseFoldersToIndex()
    #expect(locationModel.indexingError == .folderLocation(.volumeNotMounted))
    #expect(locationModel.indexingError?.userMessage.contains("Mount it in Finder") == true)
}

@MainActor
@Test func appModelRefreshesVolumeAvailabilityAfterRemount() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = FakeMountResolver(path: nil)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
        mountResolver: resolver
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    guard case .ready(let offline) = model.libraryState else {
        Issue.record("expected offline snapshot")
        return
    }
    #expect(offline.volumeStatus?.availability == .unavailable)

    await model.indexEverything()
    #expect(model.indexingError == .volumeUnavailable)
    resolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    guard case .ready(let online) = model.libraryState else {
        Issue.record("expected online snapshot")
        return
    }
    #expect(online.volumeStatus?.availability == .available)
    #expect(model.indexingError == nil)
    #expect(online.coverage?.activeJob?.status == .queued)
    await model.resumeIndexing()
    #expect(model.indexingError == nil)
    guard case .ready(let resumed) = model.libraryState else {
        Issue.record("expected resumed snapshot")
        return
    }
    #expect(resumed.coverage?.activeJob == nil)
}

@MainActor
@Test func appModelIndexesOneKnownFolderWithoutTouchingOthers() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    fileSystem.resetCalls()

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.indexFolders([photos.id], again: true)
    #expect(model.indexingError == nil)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library/Photos"])
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after reindexing one folder")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 1)
    #expect(snapshot.coverage?.notIndexedFolderCount == 1)
    #expect(snapshot.coverage?.activeJob == nil)
}
