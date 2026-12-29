// Covers features/browsing/library-browser.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
@Test func appModelShowsDiscoveredFoldersAndLoadsSelectedFolderItems() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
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
    let root = try #require(try environment.catalogStore.rootFolder())

    let model = AppModel(openEnvironment: { environment })
    await model.start()
    #expect(model.folderRows.map(\.folder.path.displayPath) == ["Library", "Library/Photos"])
    #expect(model.folderRows.map(\.depth) == [0, 1])
    #expect(model.selectedFolderID == root.id)
    #expect(model.folderContents?.folder?.indexState == .notIndexed)

    await model.selectFolder(photos.id)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder?.id == photos.id)
    #expect(model.folderContents?.folder?.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])
    #expect(model.browserError == nil)

    await model.refreshLibrary()
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder?.id == photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    await model.selectFolder(999)
    #expect(model.browserError == .folderNotFound)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder?.id == photos.id)

    await model.refreshLibrary()
    #expect(model.browserError == nil)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])
}

@MainActor
@Test func appModelShowsPartialResultsWhileIndexingAndUnreachedFoldersAsNotIndexedAfterPause() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "root.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let gate = AppTestGate()
    defer { gate.open() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: FakeDecoder(before: { if $0.contains("Library/Photos") { gate.blockUntilOpen() } })
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(
        openEnvironment: { environment },
        pollInterval: .milliseconds(5),
        folderListInterval: .zero
    )
    await model.start()

    let task = Task { await model.indexEverything() }
    // The photo is in the catalog a moment before its folder is done.
    await waitUntil {
        model.folderContents?.folder?.indexState == .indexed
            && model.folderContents?.items.map(\.displayName) == ["root.jpg"]
            && model.folderRows.contains { $0.folder.path.displayPath == "Library/Photos" }
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.folder?.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["root.jpg"])
    let partial = try environment.getIndexCoverage.execute()
    #expect(partial.isPartial)
    #expect(partial.indexedFolderCount == 1)
    #expect(partial.indexingFolderCount == 1)
    #expect(model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.indexState == .indexing)

    model.cancelIndexing()
    await task.value
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    let childID = try #require(
        model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.id
    )
    await model.selectFolder(childID)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(model.folderContents?.folder?.indexState == .notIndexed)
    #expect(model.folderContents?.items.isEmpty == true)
    #expect(model.browserError == nil)
}

@MainActor
@Test func appModelShowsNotIndexedFolderAndIndexesItOnDemand() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos/2024": [
            FileEntry(name: "old.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "parent.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "2024", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos/2024")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folders = try environment.catalogStore.folders()
    let photos = try #require(folders.first { $0.path.displayPath == "Library/Photos" })
    #expect(photos.indexState == .notIndexed)

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.selectFolder(photos.id)
    #expect(model.folderContents?.folder?.indexState == .notIndexed)
    #expect(model.folderContents?.items.isEmpty == true)

    await model.indexFolders([photos.id])
    #expect(model.indexingError == nil)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder?.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["parent.jpg"])
    let root = try #require(try environment.catalogStore.rootFolder())
    #expect(root.indexState == .notIndexed)
    #expect(try environment.getIndexCoverage.execute().isPartial)
}

@MainActor
@Test func appModelKeepsSelectionAndUpdatesCoverageWhenIndexingFinishes() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "root.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let gate = AppTestGate()
    defer { gate.open() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: FakeDecoder(before: { if $0.contains("Library/Photos") { gate.blockUntilOpen() } })
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(
        openEnvironment: { environment },
        pollInterval: .milliseconds(5),
        folderListInterval: .zero
    )
    await model.start()

    let indexingTask = Task { await model.indexEverything() }
    await waitUntil {
        model.folderRows.contains { $0.folder.path.displayPath == "Library/Photos" }
            && model.isIndexing
    }
    let childID = try #require(
        model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.id
    )
    await model.selectFolder(childID)
    #expect(model.selectedFolderID == childID)
    #expect(model.isIndexing)

    gate.open()
    await indexingTask.value
    #expect(model.selectedFolderID == childID)
    #expect(model.folderContents?.folder?.id == childID)
    #expect(model.folderContents?.folder?.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["slow.jpg"])
    guard case .ready(let finished) = model.libraryState else {
        Issue.record("expected complete snapshot after indexing")
        return
    }
    #expect(finished.coverage?.isComplete == true)
    #expect(finished.coverage?.activeJob == nil)
}

@MainActor
@Test func appModelKeepsCatalogedItemsVisibleWhenFolderBecomesStale() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let reads = HeldReads()
    defer { reads.release() }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: reads.decoder
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.selectFolder(photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["photo.jpg"])

    reads.hold()
    fileSystem.resetCalls()
    let task = Task { await model.indexFolders([photos.id], again: true) }
    await waitUntil { fileSystem.listedPaths.contains("/Volumes/Test/Library/Photos") }
    model.cancelIndexing()
    await task.value

    await model.selectFolder(photos.id)
    #expect(model.folderContents?.folder?.indexState == .stale)
    #expect(model.folderContents?.items.map(\.displayName) == ["photo.jpg"])
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 1)
}

@MainActor
@Test func appModelRefreshesItemsLiveWhileSelectedFolderStaysIndexing() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var entries: [FileEntry] = []
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "a%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "b%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries.append(FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000))
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library": entries])
    let reads = BatchedReads()
    defer { reads.releaseAll() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: reads.decoder
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let task = Task { await model.indexEverything() }
    await waitUntil {
        model.folderContents?.folder?.indexState == .indexing
            && model.folderContents?.items.count == 200
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.items.count == 200)
    let selectedID = try #require(model.selectedFolderID)
    await model.selectFolder(999)
    #expect(model.browserError == .folderNotFound)
    #expect(model.selectedFolderID == selectedID)
    reads.releaseSecondBatch()
    await waitUntil {
        model.folderContents?.folder?.indexState == .indexing
            && model.folderContents?.items.count == 400
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.folder?.indexState == .indexing)
    #expect(model.folderContents?.folder?.id == model.selectedFolderID)
    #expect(model.folderContents?.items.count == 400)
    #expect(model.browserError == .folderNotFound)
    guard case .ready(let during) = model.libraryState else {
        Issue.record("expected indexing snapshot")
        return
    }
    #expect(during.coverage?.indexedFolderCount == 0)
    #expect(during.coverage?.indexingFolderCount == 1)
    #expect(during.coverage?.activeJob?.status == .running)

    model.cancelIndexing()
    await task.value
    #expect(!model.isIndexing)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 1)
}
