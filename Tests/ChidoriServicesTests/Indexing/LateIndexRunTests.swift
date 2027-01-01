// Covers the late-run scenarios in features/indexing/index-jobs.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// How the older run's blocked read ends once a newer run has started.
///
/// A paused run ends at once, before its read does (see `StalledReadTests`).
/// The runs here were never paused, so only their lost token can stop them.
enum LateRead: CaseIterable, Sendable {
    case returns
    case fails

    var error: (any Error)? {
        self == .fails ? ImageDecodingError.toolUnavailable : nil
    }
}

/// Everything a late run could change, compared before and after it ends.
struct CatalogState: Equatable {
    let folders: [Folder]
    let items: [MediaItem]
    let job: IndexJob?

    init(_ database: CatalogDatabase) throws {
        folders = try database.folders()
        items = try folders.flatMap { try database.mediaItems(inFolder: $0.id) }
        job = try database.activeIndexJob()
    }
}

// The time limit only ends a test whose expected read never starts; nothing
// waits for it when the test passes.
@Suite(.timeLimit(.minutes(1)))
struct LateIndexRunTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let photos = StalledReads()
    private let hasher = StalledReads()
    private let mountResolver = FakeMountResolver(path: testMountPath)
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        indexer = CatalogIndexer(
            store: catalog.database,
            writer: catalog.writer,
            fileSystem: fileSystem,
            decoder: photos.decoder,
            connection: FakeVolumeConnection(mountResolver: mountResolver),
            contentHasher: hasher,
            clock: FakeClock(),
            randomSeed: 7,
            batchSize: 1,
            eventLog: nil
        )
    }

    @Test(arguments: LateRead.allCases)
    func lateRunLeavesTheResumedJobAlone(lateRead: LateRead) async throws {
        fileSystem.set(absolute("Library"), [file("old.jpg")])
        let job = try queueEverything(catalog)
        let first = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)

        fileSystem.set(absolute("Library"), [file("new.jpg")])
        let resumed = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(2)
        let before = try CatalogState(catalog.database)
        #expect(before.job?.id == job.id)
        #expect(before.job?.status == .running)

        photos.release(1, throwing: lateRead.error)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try CatalogState(catalog.database) == before)

        photos.open()
        let report = try #require(try await resumed.value)
        #expect(report.jobID == job.id)
        #expect(report.processedFolderCount == 1)
        try expectOnlyItem("new.jpg", inFolder: catalog.root.id)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    /// The event log says that the older run stopped, not that it failed with
    /// whatever its last read said.
    /// A listing that fails late is an error of the run that no check of its token has seen.
    @Test func theLogSaysThatALateRunStoppedAfterAFailedListing() async throws {
        let test = LogTest()
        let indexer = CatalogIndexer(
            store: catalog.database,
            writer: catalog.writer,
            fileSystem: fileSystem,
            decoder: FakeDecoder(),
            connection: FakeVolumeConnection(mountResolver: mountResolver),
            contentHasher: hasher,
            clock: FakeClock(),
            randomSeed: 7,
            eventLog: test.log
        )
        let listings = StalledReads()
        defer { listings.open() }
        fileSystem.set(absolute("Library"), [file("old.jpg")])
        fileSystem.setBeforeListing { _ in try? listings.block() }
        _ = try queueEverything(catalog)
        let first = Task { try await indexer.runNextJob() }
        try await listings.waitForBlocked(1)
        let resumed = Task { try await indexer.runNextJob() }
        try await listings.waitForBlocked(2)

        fileSystem.fail(absolute("Library"), .unavailable)
        listings.release(1)
        await #expect(throws: CancellationError.self) { try await first.value }
        fileSystem.clearFailure(absolute("Library"))
        listings.open()
        _ = try await resumed.value
        await test.log.waitUntilSaved()

        #expect(test.store.events.map(\.state) == [.stopped, .done])
    }

    @Test(arguments: LateRead.allCases)
    func theLogSaysThatALateRunStopped(lateRead: LateRead) async throws {
        let test = LogTest()
        let indexer = CatalogIndexer(
            store: catalog.database,
            writer: catalog.writer,
            fileSystem: fileSystem,
            decoder: photos.decoder,
            connection: FakeVolumeConnection(mountResolver: mountResolver),
            contentHasher: hasher,
            clock: FakeClock(),
            randomSeed: 7,
            batchSize: 1,
            eventLog: test.log
        )
        fileSystem.set(absolute("Library"), [file("old.jpg")])
        _ = try queueEverything(catalog)
        let first = Task { try await indexer.runNextJob() }
        try await photos.waitForRead(1)
        let resumed = Task { try await indexer.runNextJob() }
        try await photos.waitForRead(2)

        photos.release(1, throwing: lateRead.error)
        await #expect(throws: CancellationError.self) { try await first.value }
        photos.open()
        _ = try await resumed.value
        await test.log.waitUntilSaved()

        #expect(test.store.events.map(\.state) == [.stopped, .done])
    }

    @Test(arguments: LateRead.allCases)
    func lateRunLeavesADifferentJobAlone(lateRead: LateRead) async throws {
        let folder = try addFolder("A", state: .notIndexed)
        fileSystem.set(absolute("Library/A"), [file("old.jpg")])
        let firstJob = try queueFolders(catalog, [folder.id])
        let first = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)

        // The run doesn't notice that its job is interrupted.
        _ = try catalog.database.interruptActiveIndexJob()
        #expect(try await indexer.abandonJob())
        #expect(try jobStatus(catalog.database, id: firstJob.id) == nil)
        fileSystem.set(absolute("Library"), [directory("A")])
        fileSystem.set(absolute("Library/A"), [file("new.jpg")])
        let secondJob = try queueEverything(catalog)
        let second = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(2)
        let before = try CatalogState(catalog.database)
        #expect(before.job?.id == secondJob.id)
        #expect(before.job?.status == .running)

        photos.release(1, throwing: lateRead.error)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try CatalogState(catalog.database) == before)

        photos.open()
        let report = try #require(try await second.value)
        #expect(report.jobID == secondJob.id)
        #expect(report.processedFolderCount == 2)
        try expectOnlyItem("new.jpg", inFolder: folder.id)
        #expect(try jobStatus(catalog.database, id: secondJob.id) == "completed")
    }

    @Test(arguments: [nil, ContentHashingError.unavailable])
    func lateRescanLeavesTheIndexJobAlone(hashingError: ContentHashingError?) async throws {
        let folder = try addFolder("A", state: .indexed)
        try addItem("a.jpg", in: folder)
        fileSystem.set(absolute("Library/A"), [file("a.jpg")])
        let rescan = Task { [indexer] in
            try await indexer.rescanFolder(folder.id, policy: .scheduled)
        }
        try await hasher.waitForRead(1)

        let job = try queueFolders(catalog, [folder.id])
        let run = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)
        let before = try CatalogState(catalog.database)
        #expect(before.job?.status == .running)

        hasher.release(1, throwing: hashingError)
        await #expect(throws: CancellationError.self) { try await rescan.value }
        #expect(try CatalogState(catalog.database) == before)

        photos.open()
        let report = try #require(try await run.value)
        #expect(report.jobID == job.id)
        #expect(try catalog.database.folder(id: folder.id)?.indexState == .indexed)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    @Test func lateRescanLeavesANewerRescanAlone() async throws {
        let folder = try addFolder("A", state: .indexed)
        try addItem("a.jpg", in: folder)
        fileSystem.set(absolute("Library/A"), [file("a.jpg")])
        let late = Task { [indexer] in
            try await indexer.rescanFolder(folder.id, policy: .scheduled)
        }
        try await hasher.waitForRead(1)

        // A folder-open rescan never hashes, so this one isn't blocked.
        _ = try await indexer.rescanFolder(folder.id, policy: .folderOpen)
        let before = try CatalogState(catalog.database)

        hasher.release(1, throwing: ContentHashingError.unavailable)
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(try CatalogState(catalog.database) == before)
        #expect(try catalog.database.folder(id: folder.id)?.indexState == .indexed)
    }

    @Test func rescanIsRefusedWhileAnIndexJobRuns() async throws {
        let rescanned = try addFolder("A", state: .indexed)
        fileSystem.set(absolute("Library/A"), [])
        let indexing = try addFolder("B", state: .notIndexed)
        fileSystem.set(absolute("Library/B"), [file("b.jpg")])
        let job = try queueFolders(catalog, [indexing.id])
        let run = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)
        let before = try CatalogState(catalog.database)

        await #expect(throws: CatalogError.indexJobAlreadyActive) {
            try await indexer.rescanFolder(rescanned.id)
        }
        #expect(try CatalogState(catalog.database) == before)

        photos.open()
        #expect(try await run.value?.jobID == job.id)
        try expectOnlyItem("b.jpg", inFolder: indexing.id)
    }

    @Test func lateRunStopsEvenIfTheNewerRunCannotStart() async throws {
        fileSystem.set(absolute("Library"), [file("old.jpg")])
        _ = try queueEverything(catalog)
        let first = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)

        mountResolver.setPath(nil)
        await #expect(throws: IndexingError.volumeUnavailable) {
            try await indexer.runNextJob()
        }
        mountResolver.setPath(testMountPath)
        let before = try CatalogState(catalog.database)
        #expect(before.job?.status == .interrupted)

        photos.release(1)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try CatalogState(catalog.database) == before)
    }

    @Test func jobLeftRunningByACrashDoesNotBlockRescans() async throws {
        let rescanned = try addFolder("A", state: .notIndexed)
        fileSystem.set(absolute("Library/A"), [])
        _ = try queueFolders(catalog, [rescanned.id])
        // An earlier run that has ended must not count as active either.
        _ = try await indexer.runNextJob()
        let unfinished = try addFolder("B", state: .notIndexed)
        _ = try queueFolders(catalog, [unfinished.id])
        _ = try catalog.writer.startNextIndexJob()
        #expect(try catalog.database.activeIndexJob()?.status == .running)

        _ = try await indexer.rescanFolder(rescanned.id)
        #expect(try catalog.database.folder(id: rescanned.id)?.indexState == .indexed)
    }

    @Test func rescanTakesOverFromARunWhoseJobIsAlreadyPaused() async throws {
        let rescanned = try addFolder("A", state: .indexed)
        fileSystem.set(absolute("Library/A"), [])
        let indexing = try addFolder("B", state: .notIndexed)
        fileSystem.set(absolute("Library/B"), [file("b.jpg")])
        _ = try queueFolders(catalog, [indexing.id])
        let run = Task { [indexer] in try await indexer.runNextJob() }
        try await photos.waitForRead(1)
        // The run doesn't notice that its job is interrupted.
        _ = try catalog.database.interruptActiveIndexJob()

        _ = try await indexer.rescanFolder(rescanned.id)
        let before = try CatalogState(catalog.database)
        #expect(before.job?.status == .interrupted)

        photos.release(1)
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try CatalogState(catalog.database) == before)
    }

    private func addFolder(_ name: String, state: IndexState) throws -> Folder {
        try catalog.database.seedFolder(parentID: catalog.root.id, path: "Library/" + name, indexState: state)
    }

    /// Adds an item without a fingerprint, so a scheduled rescan hashes it.
    private func addItem(_ name: String, in folder: Folder) throws {
        try catalog.database.upsertMediaItems([
            MediaItemDraft(
                volumeID: folder.volumeID,
                folderID: folder.id,
                kind: .photo,
                path: try RelativePath(folder.path.displayPath + "/" + name),
                metadata: .photo(try PhotoMetadata(width: 100, height: 50)),
                fileSize: 100,
                modifiedAt: 1_000,
                dateAdded: 5_000
            )
        ])
    }

    private func expectOnlyItem(_ name: String, inFolder folderID: Int64) throws {
        let names = try catalog.database.mediaItems(inFolder: folderID).map(\.displayName)
        #expect(names == [name])
        #expect(try catalog.database.folder(id: folderID)?.indexState == .indexed)
    }
}
