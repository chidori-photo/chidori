import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func rescanEntry(_ name: String, size: Int64 = 100, modified: Int64 = 1_000) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

private func rescanFingerprint() throws -> ContentFingerprint {
    try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
}

private struct UnavailableHasher: ContentHasher {
    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        throw ContentHashingError.unavailable
    }
}

@MainActor
private func makeIndexedFolderEnvironment(
    directory: URL,
    listing: [String: [FileEntry]],
    hasher: CountingHasher
) async throws -> (AppEnvironment, FakeFileSystem, Folder) {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem(listing)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        hasher: hasher
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    return (environment, fileSystem, photos)
}

@MainActor
@Test func appModelOpeningIndexedFolderRescansExternalChangesWithoutHashing() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let (environment, fileSystem, photos) = try await makeIndexedFolderEnvironment(
        directory: directory,
        listing: ["/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")]],
        hasher: hasher
    )
    fileSystem.setListing(
        [rescanEntry("a.jpg"), rescanEntry("b.jpg")],
        at: "/Volumes/Test/Library/Photos"
    )
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    await model.selectFolder(photos.id)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])
    #expect(hasher.calls == 0)
    #expect(model.isRescanning == false)
    #expect(!fileSystem.listedOnMainThread)
}

@MainActor
@Test func appModelOpeningNotIndexedFolderDoesNotRescanIt() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let fileSystem = FakeFileSystem([:])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        hasher: hasher
    )
    try addLibraryRoot(to: environment)
    let root = try #require(try environment.catalogStore.rootFolder())
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    fileSystem.resetCalls()

    await model.selectFolder(root.id)
    #expect(model.folderContents?.folder.indexState == .notIndexed)
    #expect(fileSystem.listedPaths.isEmpty)
    #expect(hasher.calls == 0)
}

@MainActor
@Test func appModelScheduledRescanAdoptsRenameAndMarksMissingFile() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let (environment, fileSystem, photos) = try await makeIndexedFolderEnvironment(
        directory: directory,
        listing: ["/Volumes/Test/Library/Photos": [
            rescanEntry("old.jpg"),
            rescanEntry("keep.jpg"),
        ]],
        hasher: hasher
    )
    let originalItems = try environment.catalogStore.mediaItems(inFolder: photos.id)
    let oldItem = try #require(originalItems.first { $0.displayName == "old.jpg" })
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.selectFolder(photos.id)
    #expect(hasher.calls == 0)

    // First scheduled rescan backfills fingerprints for existing items.
    await model.rescanIndexedFolders(policy: .scheduled)
    #expect(hasher.calls == 2)
    #expect(model.folderContents?.items.map(\.displayName) == ["keep.jpg", "old.jpg"])

    // Rename old.jpg to newname.jpg while keep.jpg stays present.
    fileSystem.resetCalls()
    hasher.resetCalls()
    fileSystem.setListing(
        [rescanEntry("newname.jpg"), rescanEntry("keep.jpg")],
        at: "/Volumes/Test/Library/Photos"
    )
    await model.rescanIndexedFolders(policy: .scheduled)

    #expect(model.folderContents?.items.map(\.displayName) == ["keep.jpg", "newname.jpg"])
    let renamed = try #require(model.folderContents?.items.first { $0.displayName == "newname.jpg" })
    #expect(renamed.id == oldItem.id)
    #expect(!renamed.isMissing)

    // Once the rename is settled, removing keep.jpg leaves it missing.
    fileSystem.setListing(
        [rescanEntry("newname.jpg")],
        at: "/Volumes/Test/Library/Photos"
    )
    await model.rescanIndexedFolders(policy: .scheduled)
    #expect(model.folderContents?.items.map(\.displayName) == ["keep.jpg", "newname.jpg"])
    let missing = try #require(model.folderContents?.items.first { $0.displayName == "keep.jpg" })
    #expect(missing.isMissing)
    #expect(!fileSystem.listedOnMainThread)
}

@MainActor
@Test func appModelRunsScheduledRescansPeriodically() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let (environment, fileSystem, photos) = try await makeIndexedFolderEnvironment(
        directory: directory,
        listing: ["/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")]],
        hasher: hasher
    )
    let model = AppModel(
        openEnvironment: { environment },
        pollInterval: .milliseconds(5),
        scheduledRescanInterval: .milliseconds(20)
    )
    await model.start()
    let scheduler = Task { await model.runScheduledRescans() }
    defer { scheduler.cancel() }

    await waitUntil { hasher.calls > 0 }
    #expect(hasher.calls > 0)
    fileSystem.setListing(
        [rescanEntry("a.jpg"), rescanEntry("b.jpg")],
        at: "/Volumes/Test/Library/Photos"
    )
    await waitUntil {
        (try? environment.catalogStore.mediaItems(inFolder: photos.id).map(\.displayName))
            == ["a.jpg", "b.jpg"]
    }
    #expect(
        try environment.catalogStore.mediaItems(inFolder: photos.id).map(\.displayName)
            == ["a.jpg", "b.jpg"]
    )
    scheduler.cancel()
    await scheduler.value
    #expect(!fileSystem.listedOnMainThread)
    #expect(!hasher.ranOnMainThread)
}

@MainActor
@Test func appModelFolderOpenRescanFailureKeepsItemsAndReportsRescanError() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let mountResolver = MutableMountResolver("/Volumes/Test")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        mountResolver: mountResolver,
        hasher: CountingHasher(fingerprint: try rescanFingerprint())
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

    mountResolver.setPath(nil)
    await model.selectFolder(photos.id)

    #expect(model.rescanError == .volumeUnavailable)
    let message = try #require(model.rescanError?.userMessage)
    #expect(message.contains("volume"))
    #expect(!message.contains("Indexing"))
    #expect(model.indexingError == nil)
    #expect(model.folderContents?.folder.indexState == .stale)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg"])

    mountResolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    #expect(model.rescanError == nil)
    #expect(model.folderContents?.folder.indexState == .stale)
}

@MainActor
@Test func appModelScheduledRescanReportsHasherDisconnectAndRequestsRetry() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        hasher: UnavailableHasher()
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

    let ran = await model.rescanIndexedFolders(policy: .scheduled)
    #expect(!ran)
    #expect(model.rescanError == .volumeDisconnected)
    #expect(try environment.catalogStore.folder(id: photos.id)?.indexState == .stale)
}

@MainActor
@Test func appModelSkipsScheduledRescanWhenVolumeUnavailable() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let mountResolver = MutableMountResolver("/Volumes/Test")
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        mountResolver: mountResolver,
        hasher: hasher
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
    mountResolver.setPath(nil)
    await model.refreshLibrary()
    fileSystem.resetCalls()

    let ran = await model.rescanIndexedFolders(policy: .scheduled)
    #expect(!ran)
    #expect(fileSystem.listedPaths.isEmpty)
    #expect(hasher.calls == 0)
    #expect(try environment.catalogStore.folder(id: photos.id)?.indexState == .indexed)
}

/// Returns once `condition` is true, however long a busy Mac takes. If it never
/// is, the test's `.timeLimit` cancels the test, which makes the sleep throw.
@MainActor
private func waitForState(_ condition: () -> Bool) async throws {
    while !condition() {
        try await Task.sleep(for: .milliseconds(5))
    }
}

// The time limit only ends a run that hangs; the test doesn't measure with it.
@MainActor
@Test(.timeLimit(.minutes(2)))
func appModelScheduledRescanRetriesAfterVolumeReturns() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let mountResolver = MutableMountResolver("/Volumes/Test")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [rescanEntry("a.jpg")],
    ])
    let hasher = CountingHasher(fingerprint: try rescanFingerprint())
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        mountResolver: mountResolver,
        hasher: hasher
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    mountResolver.setPath(nil)
    let fullInterval = Duration.seconds(2)
    let model = AppModel(
        openEnvironment: { environment },
        pollInterval: .milliseconds(5),
        scheduledRescanInterval: fullInterval,
        scheduledRescanRetryInterval: .milliseconds(20)
    )
    await model.start()
    let scheduler = Task { await model.runScheduledRescans() }
    defer { scheduler.cancel() }

    // Between the next two attempts lies one whole wait. `Task.sleep` never
    // ends early, so without the short retries every round takes at least the
    // full interval, and none can count as quick. On a busy Mac some rounds are
    // slow as well, because all tests share the main actor. Those are repeated.
    try await waitForState { model.scheduledRescanAttempts >= 1 }
    var quickRounds = 0
    var slowRounds = 0
    while quickRounds < 5 && slowRounds < 10 {
        let attemptsBefore = model.scheduledRescanAttempts
        let start = ContinuousClock.now
        try await waitForState { model.scheduledRescanAttempts >= attemptsBefore + 2 }
        if ContinuousClock.now - start < fullInterval {
            quickRounds += 1
        } else {
            slowRounds += 1
        }
    }
    #expect(quickRounds == 5, "\(slowRounds) rounds took a full interval or longer")
    #expect(hasher.calls == 0)
    mountResolver.setPath("/Volumes/Test")
    try await waitForState { hasher.calls > 0 }
    #expect(model.rescanError == nil)
    scheduler.cancel()
    await scheduler.value
}

@MainActor
@Test func appModelQueuesNewestFolderOpenRescanDuringActiveRescan() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let decoder = HoldableDecoder()
    defer { decoder.release() }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/A": [rescanEntry("a0.jpg")],
        "/Volumes/Test/Library/B": [rescanEntry("b0.jpg")],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: decoder,
        hasher: CountingHasher(fingerprint: try rescanFingerprint())
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/A")),
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/B")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folders = try environment.catalogStore.folders()
    let folderA = try #require(folders.first { $0.path.displayPath == "Library/A" })
    let folderB = try #require(folders.first { $0.path.displayPath == "Library/B" })
    fileSystem.setListing(
        [rescanEntry("a0.jpg"), rescanEntry("aNew.jpg")],
        at: "/Volumes/Test/Library/A"
    )
    fileSystem.setListing(
        [rescanEntry("b0.jpg"), rescanEntry("bNew.jpg")],
        at: "/Volumes/Test/Library/B"
    )
    decoder.hold()

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    let selectingA = Task { await model.selectFolder(folderA.id) }
    await waitUntil { model.isRescanning }
    await model.indexFolders([folderB.id])
    #expect(try environment.catalogStore.activeIndexJob() == nil)
    await model.selectFolder(folderB.id)
    #expect(model.selectedFolderID == folderB.id)
    #expect(model.isRescanning)
    decoder.release()
    await selectingA.value
    await waitUntil {
        model.folderContents?.items.map(\.displayName) == ["b0.jpg", "bNew.jpg"]
    }
    #expect(model.selectedFolderID == folderB.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["b0.jpg", "bNew.jpg"])
    #expect(!model.isRescanning)
}
