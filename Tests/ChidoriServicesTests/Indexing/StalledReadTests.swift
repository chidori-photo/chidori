// Covers stalled reads, time limits and Pause in
// features/indexing/nas-outages.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The call that is blocked when the user pauses.
enum BlockedCall: CaseIterable, Sendable {
    case mountLookup
    case listing
    case metadata
}

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct StalledReadTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let connection = FakeVolumeConnection(
        mountResolver: FakeMountResolver(path: testMountPath)
    )
    private let timeLimit = ManualTimeLimit()

    init() throws {
        catalog = try makeCatalog()
    }

    // MARK: - Checking again and again whether the NAS is back

    @Test func repeatedConnectionChecksLeaveOneReadBehind() async throws {
        let stall = StalledReads()
        defer { stall.open() }
        connection.setBeforeMountLookup { try? stall.block() }
        let limit = ManualTimeLimit()
        let indexer = CatalogIndexer(
            store: catalog.database, writer: catalog.database, fileSystem: fileSystem, decoder: stall.decoder,
            connection: connection, contentHasher: NoopContentHasher(), clock: FakeClock(),
            randomSeed: 7,
            repeatedCheckReader: NASReader(maxReads: 1, maxThreads: 1) { limit.schedule($0) }, eventLog: nil)

        for number in 1...3 {
            let check = Task { await indexer.checkNAS() }
            try await waitUntil { limit.waitingCount > 0 }
            limit.pass()
            #expect(await check.value == .silent, "\(number)")
        }
        #expect(stall.blockedCount == 1)

        stall.open()
        try await waitUntil { stall.allEnded }
        #expect(await indexer.checkNAS() == .answers)
    }

    // MARK: - Pause

    @Test(arguments: BlockedCall.allCases)
    func pauseTakesEffectWhileTheCallIsStillBlocked(call: BlockedCall) async throws {
        let stall = StalledReads(blocks: { _ in call == .metadata })
        defer { stall.open() }
        fileSystem.set(absolute("Library"), [file("a.jpg")])
        switch call {
        case .mountLookup: connection.setBeforeMountLookup { try? stall.block() }
        case .listing: fileSystem.setBeforeListing { _ in try? stall.block() }
        case .metadata: break
        }
        let indexer = makeIndexer(decoder: stall.decoder)
        let job = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(stall.blockedCount == 1)
        #expect(try catalog.database.activeIndexJob()?.status
            == (call == .mountLookup ? .queued : .interrupted))

        // Everything else works while that call is still blocked.
        stall.letNewReadsPass()
        #expect(try await indexer.runNextJob()?.jobID == job.id)
        _ = try await indexer.rescanFolder(catalog.root.id)
        #expect(stall.blockedCount == 1)
        #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).map(\.kind) == [.photo])

        // Its late result changes nothing, not even for a job started since.
        fileSystem.set(absolute("Library"), [file("a.jpg"), file("b.jpg")])
        let newJob = try queueEverything(catalog)
        let before = try CatalogState(catalog.database)
        stall.open()
        try await waitUntil { stall.allEnded }
        #expect(try CatalogState(catalog.database) == before)
        #expect(try await indexer.runNextJob()?.jobID == newJob.id)
        #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).count == 2)
    }

    /// The lookup has ended, but the run hasn't continued yet. To pause in
    /// between, the test keeps the indexer busy with another call.
    @Test func pauseRightAfterTheMountLookupLeavesTheJobQueued() async throws {
        let lookup = StalledReads()
        let busy = StalledReads()
        defer {
            lookup.open()
            busy.open()
        }
        connection.setBeforeMountLookup { try? lookup.block() }
        let store = CountingStore(base: catalog.database)
        store.setBeforeFolderLookup { try? busy.block() }
        let reader = makeReader()
        let indexer = CatalogIndexer(
            store: store,
            writer: catalog.writer,
            fileSystem: fileSystem,
            decoder: FakeDecoder(),
            connection: connection,
            contentHasher: NoopContentHasher(),
            clock: FakeClock(),
            randomSeed: 7,
            reader: reader,
            eventLog: nil
        )
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await lookup.waitForBlocked(1)
        let unknownFolder = Task { try await indexer.rescanFolder(999) }
        try await busy.waitForBlocked(1)
        lookup.open()
        try await waitUntil { reader.runningCount == 0 }
        run.cancel()
        busy.open()

        await #expect(throws: CancellationError.self) { try await run.value }
        await #expect(throws: CatalogError.folderNotFound(999)) { try await unknownFolder.value }
        #expect(try catalog.database.activeIndexJob()?.status == .queued)
        #expect(fileSystem.listedPaths.isEmpty)
    }

    @Test func stuckReadsStayWithinTheirLimitOverSeveralPauses() async throws {
        let stall = StalledReads()
        defer { stall.open() }
        fileSystem.set(absolute("Library"), (0..<10).map { file("\($0).jpg") })
        let indexer = makeIndexer(decoder: stall.decoder, maxReads: 2, maxThreads: 5)
        let job = try queueEverything(catalog)

        for round in 1...4 {
            let run = Task { try await indexer.runNextJob() }
            try await stall.waitForBlocked(min(round * 2, 5))
            run.cancel()
            await #expect(throws: CancellationError.self) { try await run.value }
        }
        #expect(stall.maxBlockedCount == 5)

        stall.open()
        #expect(try await indexer.runNextJob()?.jobID == job.id)
        #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).count == 10)
    }

    // MARK: - Sixteen reads at once

    @Test func nextReadStartsAsSoonAsOneOfSixteenEnds() async throws {
        let stall = StalledReads()
        defer { stall.open() }
        fileSystem.set(absolute("Library"), (0..<20).map { file("\($0).jpg") })
        // The reader the app uses, with its default limits.
        let indexer = ChidoriServicesTests.makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: stall.decoder,
            connection: connection,
            reader: NASReader()
        )
        _ = try queueEverything(catalog)
        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(16)
        stall.release(5)
        try await stall.waitForRead(17)
        try await stall.waitForBlocked(16)

        stall.open()
        #expect(try await run.value?.indexedMediaCount == 20)
        #expect(stall.maxBlockedCount == 16)
    }

    /// Also covers files that can't be decoded, which need a connection check.
    @Test func orderDoesNotDependOnWhichReadEndsFirst() async throws {
        let names = (0..<40).map { $0 % 7 == 3 ? "\($0)-broken.jpg" : "\($0).jpg" }

        func run(maxReads: Int) async throws -> ([MediaItem], [Int]) {
            let catalog = try makeCatalog()
            fileSystem.set(absolute("Library"), names.map { file($0) })
            _ = try queueEverything(catalog)
            let stall = StalledReads()
            defer { stall.open() }
            let indexer = ChidoriServicesTests.makeIndexer(
                catalog: catalog,
                fileSystem: fileSystem,
                decoder: stall.decoder,
                batchSize: 15,
                reader: NASReader(maxReads: maxReads)
            )
            let run = Task { try await indexer.runNextJob() }
            for left in (1...names.count).reversed() {
                try await stall.waitForBlocked(min(maxReads, left))
                stall.releaseNewest()
            }
            _ = try await run.value
            return (
                try catalog.database.mediaItems(inFolder: catalog.root.id),
                catalog.writer.batchSizes
            )
        }

        let oneByOne = try await run(maxReads: 1)
        let sixteen = try await run(maxReads: 16)
        #expect(oneByOne.0.count == 40)
        #expect(oneByOne.1 == [15, 15, 10])
        #expect(sixteen.0 == oneByOne.0)
        #expect(sixteen.1 == oneByOne.1)
    }

    // MARK: - The time limit

    @Test func oneSlowFileIsUnsupportedAndIndexingContinues() async throws {
        let stall = StalledReads(blocks: { $0.hasSuffix("slow.jpg") })
        defer { stall.open() }
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/A"), [file("1.jpg"), file("slow.jpg"), file("z.jpg")])
        let reader = makeReader()
        let indexer = makeIndexer(decoder: stall.decoder, reader: reader)
        let job = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        try await waitUntil { reader.runningCount == 1 }
        timeLimit.pass()

        #expect(try await run.value?.jobID == job.id)
        #expect(stall.blockedCount == 1)
        let items = try catalog.database.mediaItems(inFolder: folder("A").id)
        #expect(items.map(\.displayName) == ["1.jpg", "slow.jpg", "z.jpg"])
        #expect(items.map(\.kind) == [.photo, .unsupported, .photo])
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    @Test func oneSlowFolderIsShownAsTooSlowAndIndexingContinues() async throws {
        let stall = StalledReads(blocks: { _ in false })
        defer { stall.open() }
        try addFolders(["A", "B", "C"])
        fileSystem.setBeforeListing { path in
            if path.hasSuffix("/B") {
                try? stall.block()
            }
        }
        let indexer = makeIndexer(decoder: stall.decoder)
        let job = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        // B is tried once more, after C.
        try await stall.waitForBlocked(2)
        timeLimit.pass()

        #expect(try await run.value?.jobID == job.id)
        #expect(stall.blockedCount == 2)
        #expect(try folder("B").failure == .timedOut)
        #expect(try folder("B").indexState == .notIndexed)
        #expect(try folder("A").indexState == .indexed)
        #expect(try folder("C").indexState == .indexed)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    /// The first listing of B is still stuck when the second one begins, and it changes nothing.
    @Test func pauseTakesEffectDuringTheSecondTry() async throws {
        let stall = StalledReads(blocks: { _ in false })
        defer { stall.open() }
        try addFolders(["A", "B", "C"])
        fileSystem.setBeforeListing { path in
            if path.hasSuffix("/B") {
                try? stall.block()
            }
        }
        let indexer = makeIndexer(decoder: stall.decoder)
        let job = try queueEverything(catalog)
        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        try await stall.waitForBlocked(2)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try folder("B").failure == nil)
        #expect(try folder("C").indexState == .indexed)

        stall.letNewReadsPass()
        #expect(try await indexer.runNextJob()?.jobID == job.id)
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(stall.blockedCount == 2)
    }

    /// The late run would say that B is slow, although the job is done with it.
    @Test func aLateRunRemembersNoSlowFolder() async throws {
        let stall = StalledReads(blocks: { _ in false })
        defer { stall.open() }
        try addFolders(["A", "B"])
        fileSystem.setBeforeListing { path in
            if path.hasSuffix("/B") {
                try? stall.block()
            }
        }
        let slowFolders = EphemeralSlowFolderStore()
        let indexer = makeIndexer(decoder: stall.decoder, slowFolderStore: slowFolders)
        _ = try queueEverything(catalog)
        let late = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        stall.letNewReadsPass()
        _ = try #require(try await indexer.runNextJob())

        timeLimit.pass()
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(slowFolders.load() == nil)
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    /// `B` is stalled: either its listing, or the metadata of its 40 photos.
    @Test(arguments: [BlockedCall.listing, .metadata])
    func stalledVolumeIsADisconnectAndNoMoreReadsStart(call: BlockedCall) async throws {
        let stall = StalledReads(blocks: { call == .metadata && $0.contains("/B/") })
        defer { stall.open() }
        try addFolders(["A", "B", "C"])
        fileSystem.set(absolute("Library/B"), (0..<40).map { file("\($0).jpg") })
        if call == .listing {
            fileSystem.setBeforeListing { path in
                if path.hasSuffix("/B") {
                    try? stall.block()
                }
            }
        }
        connection.setBeforeRead { try? stall.block() }
        let indexer = makeIndexer(decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        let blocked = call == .listing ? 1 : 16
        try await stall.waitForBlocked(blocked)
        timeLimit.pass()
        // The connection check reads a known file, which is stalled as well.
        try await stall.waitForBlocked(blocked + 1)
        timeLimit.pass()

        let folderB = try folder("B")
        await #expect(throws: IndexingError.volumeDisconnected(folderID: folderB.id)) {
            try await run.value
        }
        #expect(stall.startedCount == blocked + 1)
        #expect(stall.blockedCount == blocked + 1)
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try catalog.database.folders().allSatisfy { $0.failure == nil })
        #expect(try catalog.database.mediaItems(inFolder: folderB.id).isEmpty)
        #expect(try folder("A").indexState == .indexed)
    }

    /// A connection check says nothing about reads that fail after it.
    @Test func everyFailureNeedsACheckThatStartedAfterIt() async throws {
        let stall = StalledReads(blocks: { $0.contains("/B/") })
        defer { stall.open() }
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/B"), [file("1-broken.jpg"), file("2-broken.jpg")])
        let indexer = makeIndexer(decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(2)
        stall.release(1)
        try await waitUntil { [connection] in connection.readPaths.count == 1 }
        connection.setResult(.failed)
        stall.release(2)

        let folderB = try folder("B")
        await #expect(throws: IndexingError.volumeDisconnected(folderID: folderB.id)) {
            try await run.value
        }
        #expect(try catalog.database.mediaItems(inFolder: folderB.id).isEmpty)
    }

    @Test func oneCheckCoversFailuresFromBeforeIt() async throws {
        let stall = StalledReads(blocks: { $0.contains("/B/") })
        let check = StalledReads()
        defer {
            stall.open()
            check.open()
        }
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/B"), (1...10).map { file("\($0)-broken.jpg") })
        connection.setBeforeRead { try? check.block() }
        let reader = makeReader()
        let indexer = makeIndexer(decoder: stall.decoder, reader: reader)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(10)
        stall.release(1)
        try await check.waitForBlocked(1)
        // The other nine fail during the first check, so they need another one,
        // but not nine.
        stall.open()
        try await waitUntil { reader.runningCount == 1 }
        check.open()

        #expect(try await run.value?.processedFolderCount == 3)
        #expect((2..<10).contains(connection.readPaths.count))
    }

    @Test func mountLookupThatNeverAnswersIsADisconnect() async throws {
        let stall = StalledReads()
        defer { stall.open() }
        connection.setBeforeMountLookup { try? stall.block() }
        let indexer = makeIndexer(decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        timeLimit.pass()

        await #expect(throws: IndexingError.volumeDisconnected(folderID: catalog.root.id)) {
            try await run.value
        }
        #expect(try catalog.database.activeIndexJob()?.status == .queued)
    }

    /// The run hasn't started its job yet, so there is nothing to pause.
    @Test func runStillLookingForTheVolumeDoesNotStartAJobQueuedSince() async throws {
        let stall = StalledReads()
        defer { stall.open() }
        connection.setBeforeMountLookup { try? stall.block() }
        let indexer = makeIndexer(decoder: stall.decoder)
        _ = try queueEverything(catalog)
        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)

        #expect(try await indexer.abandonJob())
        let next = try queueEverything(catalog)
        stall.open()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try catalog.database.activeIndexJob() == next)
    }

    // MARK: - Rescans

    @Test(arguments: [UncachedReadResult.succeeded, .failed])
    func slowFingerprintCountsAgainstItsFileOnlyWhileTheNASAnswers(
        check: UncachedReadResult
    ) async throws {
        try addFolders(["A", "B"])
        // Another size, so the provisional item in B doesn't make matching wait
        // for it while A is checked alone.
        fileSystem.set(absolute("Library/B"), [file("photo.jpg", size: 200)])
        _ = try queueEverything(catalog)
        _ = try await makeIndexer(decoder: FakeDecoder()).runNextJob()
        let folderA = try folder("A")
        fileSystem.set(absolute("Library/A"), [file("photo.jpg"), file("slow.jpg")])
        connection.setResult(check)
        let stall = StalledReads(blocks: { $0.hasSuffix("slow.jpg") })
        defer { stall.open() }
        let indexer = makeIndexer(decoder: FakeDecoder(), hasher: stall)

        let rescan = Task { try await indexer.rescanFolder(folderA.id, policy: .scheduled) }
        try await stall.waitForBlocked(1)
        timeLimit.pass()

        if check == .succeeded {
            #expect(try await rescan.value.addedItemCount == 1)
            let items = try catalog.database.mediaItems(inFolder: folderA.id)
            #expect(items.map(\.displayName) == ["photo.jpg", "slow.jpg"])
            #expect(items.map { $0.contentFingerprint == nil } == [false, true])
            #expect(items.map(\.isProvisional) == [false, true])
        } else {
            await #expect(throws: IndexingError.volumeDisconnected(folderID: folderA.id)) {
                try await rescan.value
            }
        }
        #expect(stall.blockedCount == 1)
    }

    @Test func timedOutPresentLookupIsUndecidedWhenConnectionIsHealthy() async throws {
        let fp = try fingerprint("a", size: 100)
        fileSystem.set(absolute("Library"), [file("a.jpg"), file("new.jpg")])
        _ = try queueEverything(catalog)
        _ = try await makeIndexer(decoder: FakeDecoder()).runNextJob()
        func draft(path: String) throws -> MediaItemDraft {
            try MediaItemDraft(
                volumeID: catalog.root.volumeID,
                folderID: catalog.root.id,
                kind: .photo,
                path: try RelativePath(path),
                metadata: .photo(try PhotoMetadata(captureDate: 100, width: 10, height: 10)),
                fileSize: 100,
                modifiedAt: 1_000,
                dateAdded: 5_000,
                contentFingerprint: fp,
                isProvisional: true
            )
        }
        try catalog.database.upsertMediaItems([
            try draft(path: "Library/a.jpg"),
            try draft(path: "Library/new.jpg"),
        ])
        // Only the second one is still new.
        try catalog.database.markCompared(catalog.database.mediaItems(inFolder: catalog.root.id).filter {
            $0.displayName == "a.jpg"
        })
        let stall = StalledReads()
        defer { stall.open() }
        fileSystem.setBeforeEntry { path in
            if path.hasSuffix("a.jpg") {
                try? stall.block()
            }
        }
        let indexer = makeIndexer(decoder: FakeDecoder())
        let rescan = Task {
            try await indexer.rescanFolder(catalog.root.id, policy: .scheduled)
        }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        stall.open()
        _ = try await rescan.value

        let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
        #expect(items.first { $0.path.displayPath == "Library/a.jpg" }?.isMissing == false)
        // Matching waits instead of guessing (decision 0017), and the next check
        // finishes it.
        #expect(items.first { $0.path.displayPath == "Library/new.jpg" }?.isProvisional == true)
        _ = try await indexer.rescanFolder(catalog.root.id, policy: .scheduled)
        let later = try catalog.database.mediaItems(inFolder: catalog.root.id)
        #expect(later.count == 2)
        #expect(later.allSatisfy { !$0.isMissing && !$0.isProvisional })
    }

    // MARK: - Helpers

    private func makeReader(maxReads: Int = 16, maxThreads: Int = 64) -> NASReader {
        NASReader(
            maxReads: maxReads,
            maxThreads: maxThreads,
            afterTimeLimit: { [timeLimit] in timeLimit.schedule($0) }
        )
    }

    /// An indexer whose reads pass their time limit only when the test says so.
    private func makeIndexer(
        decoder: any ImageDecoder,
        hasher: any ContentHasher = NoopContentHasher(),
        maxReads: Int = 16,
        maxThreads: Int = 64,
        reader: NASReader? = nil,
        slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore()
    ) -> CatalogIndexer {
        ChidoriServicesTests.makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            connection: connection,
            contentHasher: hasher,
            reader: reader ?? makeReader(maxReads: maxReads, maxThreads: maxThreads),
            slowFolderStore: slowFolderStore
        )
    }

    /// Puts folders with one photo each below Library on the NAS.
    private func addFolders(_ names: [String]) throws {
        fileSystem.set(absolute("Library"), names.map { directory($0) })
        for name in names {
            fileSystem.set(absolute("Library/" + name), [file("photo.jpg")])
        }
    }

    private func folder(_ name: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.displayName == name })
    }
}
