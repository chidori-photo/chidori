// Covers pausing and browsing while the NAS is stalled in
// features/indexing/nas-outages.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Calls that block their thread, like calls to a stalled NAS, until the test
/// ends the stall. They end by themselves after 10 seconds, so that a failing
/// test can't block the others forever.
private final class Stall: @unchecked Sendable {
    private let condition = NSCondition()
    private var isStalled = true
    private var blocked = 0

    var blockedCount: Int { condition.withLock { blocked } }

    func block() {
        condition.lock()
        defer { condition.unlock() }
        blocked += 1
        let end = Date(timeIntervalSinceNow: 10)
        while isStalled, condition.wait(until: end) {}
        blocked -= 1
    }

    func end() {
        condition.withLock {
            isStalled = false
            condition.broadcast()
        }
    }
}

/// Finds the volume, but blocks once a stall is set.
private final class StallingMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var stall: Stall?

    func setStall(_ stall: Stall?) {
        lock.withLock { self.stall = stall }
    }

    func mountPath(for volume: Volume) -> String? {
        lock.withLock { stall }?.block()
        return "/Volumes/Test"
    }
}

/// Photos is indexed. Indexing the rest is blocked listing the root folder.
@MainActor
private struct StalledLibrary {
    nonisolated static let rootPath = "/Volumes/Test/Library"

    let model: AppModel
    let mountResolver = StallingMountResolver()
    let listing = Stall()
    let fileSystem: FakeFileSystem
    let photos: Folder
    let indexing: Task<Void, Never>

    init(directory: URL) async throws {
        fileSystem = FakeFileSystem([
            Self.rootPath: [FileEntry(name: "Photos", kind: .directory)],
            Self.rootPath + "/Photos": [
                FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ],
        ])
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: mountResolver
        )
        try addLibraryRoot(to: environment)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try environment.chooseIndexSubtrees.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
        ])
        _ = try await environment.indexer.runNextJob()
        photos = try #require(
            try environment.catalogStore.folders().first { $0.displayName == "Photos" }
        )
        let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
        self.model = model
        await model.start()
        fileSystem.setBeforeListing { [listing] path in
            if path == Self.rootPath {
                listing.block()
            }
        }
        indexing = Task { await model.indexRemaining() }
        await waitUntil { [listing] in listing.blockedCount == 1 }
        #expect(listing.blockedCount == 1)
    }

    var activeJob: IndexJob? { model.currentSnapshot?.coverage?.activeJob }
}

@MainActor
@Test func pausingWorksWhileAListingIsBlocked() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await StalledLibrary(directory: directory)
    defer { library.listing.end() }
    let model = library.model

    // Other folders can still be opened.
    await model.selectFolder(library.photos.id)
    #expect(model.folderContents?.folder.id == library.photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg"])
    #expect(model.browserError == nil)
    #expect(library.listing.blockedCount == 1)

    model.cancelIndexing()
    await waitUntil { !model.isIndexing }
    #expect(!model.isIndexing)
    #expect(library.listing.blockedCount == 1)
    #expect(library.activeJob?.status == .interrupted)
    #expect(model.indexingError == nil)

    // Resuming works before the blocked listing returns.
    library.fileSystem.setBeforeListing { _ in }
    await model.resumeIndexing()
    #expect(library.listing.blockedCount == 1)
    #expect(model.indexingError == nil)
    #expect(model.currentSnapshot?.coverage?.isComplete == true)
    #expect(library.activeJob == nil)
}

@MainActor
@Test func pausingWorksWhileMountLookupsAreBlockedToo() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await StalledLibrary(directory: directory)
    defer { library.listing.end() }
    let model = library.model
    let lookups = Stall()
    defer { lookups.end() }
    library.mountResolver.setStall(lookups)
    await waitUntil { lookups.blockedCount == 1 }

    model.cancelIndexing()
    await waitUntil { !model.isIndexing }
    #expect(!model.isIndexing)
    #expect(lookups.blockedCount == 1)
    #expect(library.activeJob?.status == .interrupted)
    // A lookup that doesn't answer doesn't mean that the volume is gone.
    #expect(model.currentSnapshot?.volumeStatus?.availability == .available)
}
