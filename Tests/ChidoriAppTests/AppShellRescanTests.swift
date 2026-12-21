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
}
