// Covers features/browsing/media-item-actions.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private struct ActionMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private final class ActionFileProbe: MediaItemFileProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var present: Set<String>
    private(set) var checkedPaths: [String] = []

    init(present: Set<String>) {
        self.present = present
    }

    func setPresent(_ present: Set<String>) {
        lock.lock()
        self.present = present
        lock.unlock()
    }

    func isPresent(atPath path: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        checkedPaths.append(path)
        return present.contains(path)
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        try isPresent(atPath: path + "/")
    }
}

private struct ThrowingFileProbe: MediaItemFileProbing {
    var error: any Error = CatalogError.storageFailure

    func isPresent(atPath path: String) throws -> Bool {
        throw error
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        throw error
    }
}

private struct ActionFixture {
    let photo: MediaItem
    let video: MediaItem
    let unsupported: MediaItem
    let missing: MediaItem
}

private func makeActionFixture(
    _ catalog: any CatalogStore & CatalogWriter
) throws -> ActionFixture {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    func draft(
        _ name: String,
        kind: MediaKind,
        metadata: TechnicalMetadata
    ) throws -> MediaItemDraft {
        try MediaItemDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            kind: kind,
            path: try RelativePath("Library/\(name)"),
            metadata: metadata,
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 1_000
        )
    }
    try catalog.upsertMediaItems([
        try draft("photo.jpg", kind: .photo, metadata: .photo(try PhotoMetadata(captureDate: 1))),
        try draft("clip.mkv", kind: .video, metadata: .video(try VideoMetadata(durationMilliseconds: 1_000))),
        try draft("notes.xyz", kind: .unsupported, metadata: .unsupported),
        try draft("missing.jpg", kind: .photo, metadata: .photo(try PhotoMetadata(captureDate: 2))),
    ])
    let items = try catalog.mediaItems(inFolder: root.id)
    let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.displayName, $0) })
    let missing = try #require(byName["missing.jpg"])
    try catalog.markMediaItemsMissing(ids: [missing.id])
    let itemsAfter = try catalog.mediaItems(inFolder: root.id)
    let byNameAfter = Dictionary(uniqueKeysWithValues: itemsAfter.map { ($0.displayName, $0) })
    return ActionFixture(
        photo: try #require(byNameAfter["photo.jpg"]),
        video: try #require(byNameAfter["clip.mkv"]),
        unsupported: try #require(byNameAfter["notes.xyz"]),
        missing: try #require(byNameAfter["missing.jpg"])
    )
}

private func assertActionResolutionContract(
    _ catalog: any CatalogStore & CatalogWriter
) async throws {
    let fixture = try makeActionFixture(catalog)
    let paths = [
        "/Volumes/Test/Library/photo.jpg",
        "/Volumes/Test/Library/clip.mkv",
        "/Volumes/Test/Library/notes.xyz",
    ]
    let probe = ActionFileProbe(present: Set(paths))
    let resolver = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test"),
        fileProbe: probe
    )

    let revealPhoto = try await resolver.execute(itemID: fixture.photo.id, action: .revealInFinder)
    #expect(revealPhoto.item.id == fixture.photo.id)
    #expect(revealPhoto.action == .revealInFinder)
    #expect(revealPhoto.absolutePath == "/Volumes/Test/Library/photo.jpg")
    let revealUnsupported = try await resolver.execute(itemID: fixture.unsupported.id, action: .revealInFinder)
    #expect(revealUnsupported.item.id == fixture.unsupported.id)

    let openVideo = try await resolver.execute(itemID: fixture.video.id, action: .openVideoExternally)
    #expect(openVideo.action == .openVideoExternally)
    #expect(openVideo.absolutePath == "/Volumes/Test/Library/clip.mkv")

    await #expect(throws: MediaItemActionError.unsupportedAction(.photo)) {
        _ = try await resolver.execute(itemID: fixture.photo.id, action: .openVideoExternally)
    }
    await #expect(throws: MediaItemActionError.unsupportedAction(.unsupported)) {
        _ = try await resolver.execute(itemID: fixture.unsupported.id, action: .openVideoExternally)
    }
    await #expect(throws: MediaItemActionError.itemMissing) {
        _ = try await resolver.execute(itemID: fixture.missing.id, action: .revealInFinder)
    }
    await #expect(throws: MediaItemActionError.itemNotFound(99_999)) {
        _ = try await resolver.execute(itemID: 99_999, action: .revealInFinder)
    }

    // Missing file at the resolved path.
    probe.setPresent([])
    await #expect(throws: MediaItemActionError.fileNotFound) {
        _ = try await resolver.execute(itemID: fixture.video.id, action: .openVideoExternally)
    }

    // Unmounted or blank mount path.
    let unmounted = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: nil),
        fileProbe: probe
    )
    await #expect(throws: MediaItemActionError.volumeUnavailable) {
        _ = try await unmounted.execute(itemID: fixture.photo.id, action: .revealInFinder)
    }
    for invalidMount in ["   ", "Volumes/Test", " /Volumes/Test"] {
        let invalid = ResolveMediaItemAction(
            store: catalog,
            mountResolver: ActionMountResolver(path: invalidMount),
            fileProbe: probe
        )
        await #expect(throws: MediaItemActionError.volumeUnavailable) {
            _ = try await invalid.execute(itemID: fixture.photo.id, action: .revealInFinder)
        }
    }

    // Probe I/O failures surface as actionFailed, not fileNotFound.
    let failingProbe = ThrowingFileProbe()
    let failingResolver = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test"),
        fileProbe: failingProbe
    )
    await #expect(throws: MediaItemActionError.actionFailed) {
        _ = try await failingResolver.execute(itemID: fixture.photo.id, action: .revealInFinder)
    }

    // macOS can end a call itself during a stall, before the time limit. That
    // always means a disconnect (decision 0016).
    let disconnected = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test"),
        fileProbe: ThrowingFileProbe(error: FileSystemError.unavailable)
    )
    await #expect(throws: MediaItemActionError.timedOut) {
        _ = try await disconnected.execute(itemID: fixture.photo.id, action: .revealInFinder)
    }

    // Trailing slash and root mount path join cleanly.
    let probeWithPaths = ActionFileProbe(present: Set([
        "/Volumes/Test/Library/photo.jpg",
        "/Library/photo.jpg",
    ]))
    let trailingSlash = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/Volumes/Test/"),
        fileProbe: probeWithPaths
    )
    #expect(try await trailingSlash.execute(itemID: fixture.photo.id, action: .revealInFinder).absolutePath
        == "/Volumes/Test/Library/photo.jpg")
    let rootMount = ResolveMediaItemAction(
        store: catalog,
        mountResolver: ActionMountResolver(path: "/"),
        fileProbe: probeWithPaths
    )
    #expect(try await rootMount.execute(itemID: fixture.photo.id, action: .revealInFinder).absolutePath
        == "/Library/photo.jpg")
}

@Test func fakeCatalogSatisfiesMediaItemActionResolutionContract() async throws {
    try await assertActionResolutionContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMediaItemActionResolutionContract() async throws {
    try await assertActionResolutionContract(try CatalogDatabase(path: ":memory:"))
}

/// In `ActionFileProbe`, a path that ends with "/" is a folder.
private func assertFolderResolutionContract(_ catalog: any CatalogStore & CatalogWriter) async throws {
    let root = try #require(try catalog.folder(id: makeActionFixture(catalog).photo.folderID))
    let folderID = try catalog.upsertFolder(
        volumeID: root.volumeID, parentID: root.id, path: RelativePath("Library/Trip"), indexState: .notIndexed
    ).id
    func resolver(
        mountPath: String? = "/Volumes/Test", probe: any MediaItemFileProbing
    ) -> ResolveMediaItemAction {
        ResolveMediaItemAction(
            store: catalog, mountResolver: ActionMountResolver(path: mountPath), fileProbe: probe
        )
    }
    let present = ActionFileProbe(present: ["/Volumes/Test/Library/", "/Volumes/Test/Library/Trip/"])
    #expect(try await resolver(probe: present).findFolder(id: folderID) == "/Volumes/Test/Library/Trip")
    #expect(try await resolver(probe: present).findFolder(id: root.id) == "/Volumes/Test/Library")

    await #expect(throws: MediaItemActionError.volumeUnavailable) {
        try await resolver(mountPath: nil, probe: present).findFolder(id: folderID)
    }
    // A file is in its place.
    await #expect(throws: MediaItemActionError.folderNotFound) {
        try await resolver(probe: ActionFileProbe(present: ["/Volumes/Test/Library/Trip"])).findFolder(id: folderID)
    }
    await #expect(throws: MediaItemActionError.timedOut) {
        try await resolver(probe: ThrowingFileProbe(error: FileSystemError.unavailable)).findFolder(id: folderID)
    }
    await #expect(throws: MediaItemActionError.actionFailed) {
        try await resolver(probe: ThrowingFileProbe()).findFolder(id: folderID)
    }

    // Nobody looks on the NAS for a folder that the catalog doesn't have or knows to be gone.
    let unused = ActionFileProbe(present: ["/Volumes/Test/Library/Trip/"])
    await #expect(throws: MediaItemActionError.folderNotFound) {
        try await resolver(probe: unused).findFolder(id: 99_999)
    }
    _ = try catalog.markFolderMissing(folderID: folderID)
    await #expect(throws: MediaItemActionError.folderNotFound) {
        try await resolver(probe: unused).findFolder(id: folderID)
    }
    #expect(unused.checkedPaths.isEmpty)
}

@Test func fakeCatalogSatisfiesRevealFolderResolutionContract() async throws {
    try await assertFolderResolutionContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesRevealFolderResolutionContract() async throws {
    try await assertFolderResolutionContract(try CatalogDatabase(path: ":memory:"))
}

/// Finds every file. While the stall lasts, lookups block first.
private struct StallingFileProbe: MediaItemFileProbing {
    let stall: StalledReads

    func isPresent(atPath path: String) throws -> Bool {
        try stall.block()
        return true
    }

    func isFolderPresent(atPath path: String) throws -> Bool {
        try isPresent(atPath: path)
    }
}

/// Reveal in Finder and Open in External Player while the NAS doesn't answer.
@Suite(.timeLimit(.minutes(1)))
struct MediaItemActionStallTests {
    private let database: CatalogDatabase
    private let video: MediaItem
    private let stall = StalledReads()

    init() throws {
        database = try CatalogDatabase(path: ":memory:")
        video = try makeActionFixture(database).video
    }

    @Test(arguments: MediaItemBrowserAction.allCases)
    func fileLookupThatNeverEndsFailsAfterTheTimeLimit(action: MediaItemBrowserAction) async throws {
        defer { stall.open() }
        let timeLimit = ManualTimeLimit()
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: ActionMountResolver(path: "/Volumes/Test"),
            fileProbe: StallingFileProbe(stall: stall),
            reader: NASReader(maxReads: 1, maxThreads: 4) { timeLimit.schedule($0) },
            lookup: MountPathLookup(after: { _, _ in })
        )

        let first = Task { try await resolver.execute(itemID: video.id, action: action) }
        try await stall.waitForBlocked(1)
        // The time limit starts before the lookup does.
        try #require(timeLimit.waitingCount == 1)
        timeLimit.pass()
        // Not `fileNotFound`: nobody knows whether the file is there.
        await #expect(throws: MediaItemActionError.timedOut) { try await first.value }

        // The next one works, although the first lookup still hasn't ended.
        stall.letNewReadsPass()
        let second = try await resolver.execute(itemID: video.id, action: action)
        #expect(second.absolutePath == "/Volumes/Test/Library/clip.mkv")
        #expect(stall.blockedCount == 1)
    }

    @Test func folderLookupThatNeverEndsFailsAfterTheTimeLimit() async throws {
        defer { stall.open() }
        let timeLimit = ManualTimeLimit()
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: ActionMountResolver(path: "/Volumes/Test"),
            fileProbe: StallingFileProbe(stall: stall),
            reader: NASReader(maxReads: 1, maxThreads: 4) { timeLimit.schedule($0) },
            lookup: MountPathLookup(after: { _, _ in })
        )
        let first = Task { try await resolver.findFolder(id: video.folderID) }
        try await stall.waitForBlocked(1)
        try #require(timeLimit.waitingCount == 1)
        timeLimit.pass()
        await #expect(throws: MediaItemActionError.timedOut) { try await first.value }

        stall.letNewReadsPass()
        #expect(try await resolver.findFolder(id: video.folderID) == "/Volumes/Test/Library")
    }

    @Test(arguments: MediaItemBrowserAction.allCases)
    func volumeLookupThatNeverEndsFailsAfterTheTimeLimit(action: MediaItemBrowserAction) async throws {
        defer { stall.open() }
        let timeLimit = ManualTimeLimit()
        let mountResolver = StallingMountResolver(stall: stall)
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: mountResolver,
            fileProbe: ActionFileProbe(present: ["/Volumes/Share/Library/clip.mkv"]),
            reader: NASReader(),
            lookup: MountPathLookup(after: { timeLimit.schedule($1) })
        )

        // Trying again during the stall fails the same way, on the same thread.
        for _ in 1...2 {
            let attempt = Task { try await resolver.execute(itemID: video.id, action: action) }
            try await waitUntil { timeLimit.waitingCount == 1 }
            try await stall.waitForBlocked(1)
            timeLimit.pass()
            await #expect(throws: MediaItemActionError.timedOut) { try await attempt.value }
        }
        #expect(stall.startedCount == 1)

        mountResolver.setStall(nil)
        stall.open()
        let last = try await resolver.execute(itemID: video.id, action: action)
        #expect(last.absolutePath == "/Volumes/Share/Library/clip.mkv")
    }

    @Test func stuckFileLookupsLeaveThreadsForTheNextCommand() async throws {
        defer { stall.open() }
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: ActionMountResolver(path: "/Volumes/Test"),
            fileProbe: StallingFileProbe(stall: stall)
        )
        // Canceling leaves a lookup stuck, as the time limit does.
        for number in 1...3 {
            let command = Task {
                try await resolver.execute(itemID: video.id, action: .revealInFinder)
            }
            try await stall.waitForBlocked(number)
            command.cancel()
            await #expect(throws: MediaItemActionError.actionFailed) { try await command.value }
        }

        stall.letNewReadsPass()
        _ = try await resolver.execute(itemID: video.id, action: .revealInFinder)
        #expect(stall.blockedCount == 3)
    }

    /// A NAS can take long to answer without being gone, for example after a restart.
    @Test func slowFirstLookupOfTheVolumeDelaysTheCommandInsteadOfFailingIt() async throws {
        defer { stall.open() }
        let timeLimit = ManualTimeLimit()
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: StallingMountResolver(stall: stall),
            fileProbe: ActionFileProbe(present: ["/Volumes/Share/Library/clip.mkv"]),
            reader: NASReader(),
            // The time that the status display waits is over at once.
            lookup: ResolveMediaItemAction.makeLookup { limit, stopWaiting in
                if limit == MountPathLookup.longWait {
                    stopWaiting()
                } else {
                    timeLimit.schedule(stopWaiting)
                }
            }
        )
        let command = Task {
            try await resolver.execute(itemID: video.id, action: .revealInFinder)
        }
        try await stall.waitForBlocked(1)
        try await waitUntil { timeLimit.waitingCount == 1 }
        stall.open()
        #expect(try await command.value.absolutePath == "/Volumes/Share/Library/clip.mkv")
    }

    /// The other tests decide themselves when the time is up.
    @Test func eachLookupGetsSixtySeconds() async throws {
        let waits = WaitRecorder()
        let resolver = ResolveMediaItemAction(
            store: database,
            mountResolver: ActionMountResolver(path: "/Volumes/Test"),
            fileProbe: ActionFileProbe(present: ["/Volumes/Test/Library/clip.mkv"]),
            reader: ResolveMediaItemAction.makeReader { limit, _ in waits.append(limit) },
            lookup: ResolveMediaItemAction.makeLookup { limit, _ in waits.append(limit) }
        )
        _ = try await resolver.execute(itemID: video.id, action: .revealInFinder)
        #expect(waits.all == [.seconds(60), .seconds(60)])
    }
}
