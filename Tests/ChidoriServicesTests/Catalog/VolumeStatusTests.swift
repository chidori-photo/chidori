// Covers features/indexing/volume-status.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

private final class RecordingMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private let path: String?
    private var requestedVolumeIDs: [Int64] = []

    init(path: String?) {
        self.path = path
    }

    func mountPath(for volume: Volume) -> String? {
        lock.lock()
        requestedVolumeIDs.append(volume.id)
        lock.unlock()
        return path
    }

    var requestedIDs: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return requestedVolumeIDs
    }
}

private func addRoot(
    to database: CatalogDatabase
) throws -> (RootFolder, VolumeIdentity) {
    let input = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: input,
            rootPath: try RelativePath("Library")
        )
    )
    return (root, input)
}

@Test func volumeStatusReportsAvailableWhenMountPathResolves() async throws {
    let database = try CatalogDatabase(path: ":memory:")
    let (root, identity) = try addRoot(to: database)
    let resolver = RecordingMountResolver(path: "/Volumes/Share")
    let status = try await GetVolumeStatus(store: database, mountResolver: resolver).execute()
    #expect(status.volumeID == root.volumeID)
    #expect(status.identity == identity)
    #expect(status.identity.canonicalKey == "nas.local/photos")
    #expect(status.availability == .available)
    #expect(resolver.requestedIDs == [root.volumeID])
}

@Test func volumeStatusReportsUnavailableForUnusableMountPaths() async throws {
    let database = try CatalogDatabase(path: ":memory:")
    let (root, identity) = try addRoot(to: database)
    for path in [nil, "", "   ", "Volumes/Share"] as [String?] {
        let resolver = RecordingMountResolver(path: path)
        let status = try await GetVolumeStatus(store: database, mountResolver: resolver).execute()
        #expect(status.volumeID == root.volumeID)
        #expect(status.identity == identity)
        #expect(status.availability == .unavailable)
        #expect(resolver.requestedIDs == [root.volumeID])
    }
}

@Test func volumeStatusRequiresRootFolder() async throws {
    let database = try CatalogDatabase(path: ":memory:")
    await #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try await GetVolumeStatus(
            store: database,
            mountResolver: RecordingMountResolver(path: "/Volumes/Share")
        ).execute()
    }
}

private final class MissingVolumeStore: CatalogStore, @unchecked Sendable {
    private let lock = NSLock()
    private var requestedVolumeIDs: [Int64] = []

    func rootFolder() throws -> RootFolder? {
        RootFolder(
            id: 7,
            volumeID: 99,
            path: try RelativePath("Library"),
            indexState: .notIndexed
        )
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        nil
    }

    func volume(id: Int64) throws -> Volume? {
        lock.lock()
        requestedVolumeIDs.append(id)
        lock.unlock()
        return nil
    }

    func folder(id: Int64) throws -> Folder? {
        nil
    }

    func folders() throws -> [Folder] {
        []
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        [:]
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        [:]
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        []
    }

    func activeIndexJob() throws -> IndexJob? {
        nil
    }

    var requestedIDs: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return requestedVolumeIDs
    }
}

@Test func volumeStatusMapsMissingStoredVolumeToInvalidStoredData() async {
    let store = MissingVolumeStore()
    await #expect(throws: CatalogError.invalidStoredData) {
        _ = try await GetVolumeStatus(
            store: store,
            mountResolver: RecordingMountResolver(path: "/Volumes/Share")
        ).execute()
    }
    #expect(store.requestedIDs == [99])
}

/// Finds the volume at `path`. While a stall is set, lookups block first.
private final class StallingMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var stall: StalledReads?
    private var path: String? = "/Volumes/Share"

    init(stall: StalledReads?) {
        self.stall = stall
    }

    func setStall(_ stall: StalledReads?) {
        lock.withLock { self.stall = stall }
    }

    func setPath(_ path: String?) {
        lock.withLock { self.path = path }
    }

    func mountPath(for volume: Volume) -> String? {
        try? lock.withLock { stall }?.block()
        return lock.withLock { path }
    }
}

/// `answeredBefore` says whether a lookup succeeded before the stall.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func stalledLookupsReportTheLastAnswerAndUseOneThread(answeredBefore: Bool) async throws {
    let database = try CatalogDatabase(path: ":memory:")
    _ = try addRoot(to: database)
    let stall = StalledReads()
    defer { stall.open() }
    let resolver = StallingMountResolver(stall: answeredBefore ? nil : stall)
    let timeLimit = ManualTimeLimit()
    let getStatus = GetVolumeStatus(
        store: database,
        mountResolver: resolver,
        lookup: MountPathLookup(after: { timeLimit.schedule($1) })
    )
    if answeredBefore {
        #expect(try await getStatus.execute().availability == .available)
        resolver.setStall(stall)
    }

    for _ in 1...3 {
        let status = Task { try await getStatus.execute() }
        let passTime = Task {
            while !Task.isCancelled {
                timeLimit.pass()
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        #expect(try await status.value.availability == (answeredBefore ? .available : .unavailable))
        passTime.cancel()
    }
    // On a busy Mac, the time can be up before the lookup's thread has begun.
    try await waitUntil { stall.startedCount > 0 }
    #expect(stall.startedCount == 1)

    // The next lookup after the stall finds out what is true now.
    resolver.setStall(nil)
    resolver.setPath(answeredBefore ? nil : "/Volumes/Share")
    stall.open()
    try await waitUntil { stall.allEnded }
    #expect(stall.startedCount == 1)
    #expect(try await getStatus.execute().availability == (answeredBefore ? .unavailable : .available))
}

/// A healthy NAS can be slow, for example after it was restarted.
@Test(.timeLimit(.minutes(1)))
func slowLookupIsWaitedForInsteadOfStartedAgain() async throws {
    let database = try CatalogDatabase(path: ":memory:")
    _ = try addRoot(to: database)
    let stall = StalledReads()
    defer { stall.open() }
    let waits = WaitRecorder()
    let getStatus = GetVolumeStatus(
        store: database,
        mountResolver: StallingMountResolver(stall: stall),
        lookup: MountPathLookup(after: { limit, _ in waits.append(limit) })
    )

    let statuses = (1...3).map { _ in Task { try await getStatus.execute() } }
    try await waitUntil { waits.all.count == 3 }
    try await stall.waitForBlocked(1)
    stall.open()

    for status in statuses {
        #expect(try await status.value.availability == .available)
    }
    #expect(stall.startedCount == 1)
    // Only a known path allows a short wait.
    _ = try await getStatus.execute()
    #expect(waits.all == [
        MountPathLookup.longWait, MountPathLookup.longWait, MountPathLookup.longWait,
        MountPathLookup.shortWait,
    ])
}

@Test(.timeLimit(.minutes(1)))
func answerThatComesTooLateIsUsedByTheNextRefresh() async throws {
    let database = try CatalogDatabase(path: ":memory:")
    _ = try addRoot(to: database)
    let slow = StalledReads()
    let stuck = StalledReads()
    defer {
        slow.open()
        stuck.open()
    }
    let resolver = StallingMountResolver(stall: slow)
    let timeLimit = ManualTimeLimit()
    let lookup = MountPathLookup(after: { timeLimit.schedule($1) })
    let getStatus = GetVolumeStatus(store: database, mountResolver: resolver, lookup: lookup)

    let first = Task { try await getStatus.execute() }
    try await slow.waitForBlocked(1)
    try await waitUntil { timeLimit.waitingCount == 1 }
    timeLimit.pass()
    #expect(try await first.value.availability == .unavailable)

    // The answer comes now, with nobody waiting. The next lookup never ends.
    resolver.setStall(stuck)
    slow.open()
    while await lookup.isLookingUp {
        try await Task.sleep(for: .milliseconds(1))
    }
    let second = Task { try await getStatus.execute() }
    try await stuck.waitForBlocked(1)
    try await waitUntil { timeLimit.waitingCount == 1 }
    timeLimit.pass()
    #expect(try await second.value.availability == .available)
}

private final class WaitRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [DispatchTimeInterval] = []

    var all: [DispatchTimeInterval] { lock.withLock { waits } }

    func append(_ wait: DispatchTimeInterval) {
        lock.withLock { waits.append(wait) }
    }
}
