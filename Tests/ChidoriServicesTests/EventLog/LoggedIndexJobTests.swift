// Covers "An index job is in the log" and the scenarios after it in features/app/event-log.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

private let day: Int64 = 24 * 60 * 60 * 1_000

private typealias Job = (state: EventState, severity: EventSeverity, took: Int64?, details: LoggedIndexJob)

/// The index jobs in the log, the oldest first.
private func jobs(in test: LogTest) async -> [Job] {
    await test.log.waitUntilSaved()
    return test.store.events.compactMap { event in
        guard case .indexJob(let details) = EventLogEntry(EventLogRow(id: 1, event: event)).event else { return nil }
        return (event.state, event.severity, event.endedAt.map { $0 - event.startedAt }, details)
    }
}

/// A library with a photo in it and two in its folder A.
private struct Library {
    let catalog: TestCatalog
    let fileSystem = TestFileSystem()
    /// Holds up the listing of A until the test lets it go.
    let stalls = StalledReads()
    let resolver = FakeMountResolver(path: testMountPath)
    /// The indexer's, which measures how long a run takes.
    let clock = FakeClock()

    init(holdingA: Bool = false) throws {
        catalog = try makeCatalog()
        fileSystem.set(absolute("Library"), [directory("A"), file("one.jpg")])
        fileSystem.set(absolute("Library/A"), [file("two.jpg"), file("three.jpg")])
        if holdingA {
            fileSystem.setBeforeListing { [stalls] path in
                if path.hasSuffix("/A") { try? stalls.block() }
            }
        }
    }

    func indexer(_ log: EventLog?) -> CatalogIndexer {
        makeIndexer(
            catalog: catalog, fileSystem: fileSystem, decoder: FakeDecoder(), mountResolver: resolver, clock: clock, eventLog: log)
    }

    func states() throws -> [String: IndexState] {
        Dictionary(uniqueKeysWithValues: try catalog.database.folders().map { ($0.displayName, $0.indexState) })
    }
}

@Suite(.timeLimit(.minutes(2)))
struct LoggedIndexJobTests {
    @Test func aJobHasOneEntryThatRunsAndThenSaysHowItWent() async throws {
        let library = try Library(holdingA: true)
        let test = LogTest()
        _ = try queueEverything(library.catalog)
        let indexer = library.indexer(test.log)
        let run = Task { try await indexer.runNextJob() }
        try await library.stalls.waitForBlocked(1)

        var logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.running])
        #expect(logged.map(\.took) == [nil])

        test.clock.advance(by: 90_000)
        library.clock.advance(by: 90_000)
        // Only the time the Mac was awake counts, not a clock that is set meanwhile.
        library.clock.jump(bySeconds: 3_600)
        library.stalls.open()
        _ = try await run.value

        logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.done])
        #expect(logged.map(\.severity) == [.routine])
        #expect(logged.map(\.took) == [90_000])
        #expect(logged.map(\.details) == [LoggedIndexJob(folderCount: 2, indexedCount: 2, photoCount: 3, seconds: 90)])
    }

    @Test func theEntryOfChosenFoldersHasTheirFolder() async throws {
        let library = try Library()
        _ = try queueEverything(library.catalog)
        _ = try await library.indexer(nil).runNextJob()
        let folder = try #require(try library.catalog.database.folders().first { $0.displayName == "A" })
        _ = try queueFolders(library.catalog, [folder.id])
        let test = LogTest()

        _ = try await library.indexer(test.log).runNextJob()

        #expect(await jobs(in: test).map(\.details.folder) == [LoggedFolder(path: "Library/A", id: folder.id)])
    }

    /// Each run is an entry of its own: how long it took is then plain, also if the job waited
    /// for days, and nothing has to find the earlier entry again.
    @Test func aPausedJobIsStoppedAndGoesOnInANewEntry() async throws {
        let library = try Library(holdingA: true)
        let test = LogTest()
        _ = try queueEverything(library.catalog)
        let indexer = library.indexer(test.log)
        let run = Task { try await indexer.runNextJob() }
        try await library.stalls.waitForBlocked(1)

        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }
        library.stalls.open()

        var logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.stopped])
        #expect(logged.map(\.severity) == [.routine])
        #expect(logged.map(\.details) == [LoggedIndexJob(folderCount: 2, indexedCount: 1, photoCount: 1, seconds: 0)])

        test.clock.advance(by: 3 * day)
        _ = try await indexer.runNextJob()

        logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.stopped, .done])
        #expect(logged.last?.details
            == LoggedIndexJob(isResumed: true, folderCount: 1, indexedCount: 1, photoCount: 2, seconds: 0))
    }

    @Test func aJobThatTheNASBreaksOffHasFailedWithTheCause() async throws {
        let library = try Library()
        library.fileSystem.fail(absolute("Library/A"), .unavailable)
        let test = LogTest()
        _ = try queueEverything(library.catalog)

        await #expect(throws: IndexingError.self) { _ = try await library.indexer(test.log).runNextJob() }

        let logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.failed])
        #expect(logged.map(\.severity) == [.warning])
        #expect(logged.map(\.details.cause) == [IndexJobCause.volumeDisconnected.rawValue])
        #expect(logged.map { $0.details.error?.hasPrefix("volumeDisconnected(folderID: ") } == [true])
        #expect(logged.map(\.details.indexedCount) == [1])
        #expect(logged.map(\.details.photoCount) == [1])
    }

    /// The folders that chidori knows inside one that it can't read aren't indexed.
    @Test func foldersInsideOneThatCantBeReadArentCountedAsIndexed() async throws {
        let library = try Library()
        library.fileSystem.set(absolute("Library/A"), [directory("B"), directory("C"), directory("D")])
        for name in ["B", "C", "D"] { library.fileSystem.set(absolute("Library/A/" + name), []) }
        _ = try queueEverything(library.catalog)
        _ = try await library.indexer(nil).runNextJob()
        library.fileSystem.fail(absolute("Library/A"), .permissionDenied)
        let test = LogTest()
        _ = try queueEverything(library.catalog)

        _ = try await library.indexer(test.log).runNextJob()

        #expect(await jobs(in: test).map(\.details)
            == [LoggedIndexJob(folderCount: 5, indexedCount: 1, photoCount: 1, failedCount: 1, seconds: 0)])
    }

    @Test func aFolderThatCantBeReadIsCounted() async throws {
        let library = try Library()
        library.fileSystem.fail(absolute("Library/A"), .permissionDenied)
        let test = LogTest()
        _ = try queueEverything(library.catalog)

        _ = try await library.indexer(test.log).runNextJob()

        let logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.done])
        #expect(logged.map(\.severity) == [.warning])
        #expect(logged.map(\.details)
            == [LoggedIndexJob(folderCount: 2, indexedCount: 1, photoCount: 1, failedCount: 1, seconds: 0)])
    }

    @Test func aJobThatGivesUpCountsTheFoldersThatFailed() async throws {
        let library = try Library()
        let names = (1...12).map { "broken\($0)" }
        library.fileSystem.set(absolute("Library"), names.map { directory($0) })
        for name in names { library.fileSystem.fail(absolute("Library/" + name), .permissionDenied) }
        let test = LogTest()
        _ = try queueEverything(library.catalog)

        await #expect(throws: IndexingError.tooManyFolderFailures) {
            _ = try await library.indexer(test.log).runNextJob()
        }

        let logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.failed])
        #expect(logged.map(\.details.cause) == [IndexJobCause.tooManyFailures.rawValue])
        let failed = try #require(logged.first?.details.failedCount)
        #expect(failed == IndexJobWork.maxFailuresInARow)
        #expect(logged.first?.details.indexedCount == 1)
    }

    /// Nothing was started, so there is nothing to tell.
    @Test func aJobThatCantStartHasNoEntry() async throws {
        let library = try Library()
        library.resolver.setPath(nil)
        let test = LogTest()
        _ = try queueEverything(library.catalog)

        await #expect(throws: IndexingError.self) { _ = try await library.indexer(test.log).runNextJob() }

        #expect(await jobs(in: test).isEmpty)
    }

    @Test func aJobThatChidoriDidntFinishIsInterruptedAtTheNextStart() async throws {
        let library = try Library(holdingA: true)
        let test = LogTest()
        _ = try queueEverything(library.catalog)
        let indexer = library.indexer(test.log)
        let run = Task { try await indexer.runNextJob() }
        try await library.stalls.waitForBlocked(1)
        await test.log.waitUntilSaved()

        // chidori ended here, as far as the log knows, and is opened again.
        let next = LogTest(test.store)
        next.log.record(LogTest.start("0.5.0"))

        let logged = await jobs(in: next)
        #expect(logged.map(\.state) == [.interrupted])
        #expect(logged.map(\.took) == [nil])
        library.stalls.open()
        _ = try await run.value
    }

    /// The whole job runs while the log is still busy with something else: its end takes the place
    /// of its start, so the row is never left saying that it runs.
    @Test func aJobThatEndsWhileTheLogWaitsIsOneEntry() async throws {
        let library = try Library()
        let test = LogTest()
        test.store.hang()
        test.log.record(LogTest.labels(1))
        await test.store.waitUntilItHangs()
        _ = try queueEverything(library.catalog)

        _ = try await library.indexer(test.log).runNextJob()
        test.store.goOn()

        #expect(await jobs(in: test).map(\.state) == [.done])
        #expect(test.store.events.count == 2)
        #expect(test.store.saveCount == 2)
    }

    @Test func aJobWhoseStartWasLostWithADamagedLogStillHasAnEntry() async throws {
        let library = try Library(holdingA: true)
        let test = LogTest()
        _ = try queueEverything(library.catalog)
        let indexer = library.indexer(test.log)
        let run = Task { try await indexer.runNextJob() }
        try await library.stalls.waitForBlocked(1)
        await test.log.waitUntilSaved()

        test.first.setError(.damaged)
        test.clock.advance(by: 5_000)
        library.stalls.open()
        _ = try await run.value

        let logged = await jobs(in: test)
        #expect(logged.map(\.state) == [.done])
        #expect(logged.map(\.took) == [5_000])
        #expect(test.store.events.map(\.kind) == ["chidori.entries-missing", "check.index"])
    }

    enum Trouble: CaseIterable, Sendable {
        case cantBeOpened, cantBeWritten, isDamaged, hangs
    }

    /// System invariant S10.
    @Test(arguments: Trouble.allCases)
    func aJobRunsTheSameWhateverIsWrongWithTheLog(trouble: Trouble) async throws {
        func index(_ log: EventLog?) async throws -> (IndexingReport?, [String: IndexState], String?) {
            let library = try Library()
            library.fileSystem.fail(absolute("Library/A"), .permissionDenied)
            let job = try queueEverything(library.catalog)
            let report = try await library.indexer(log).runNextJob()
            return (report, try library.states(), try jobStatus(library.catalog.database, id: job.id))
        }
        let expected = try await index(nil)

        let test = LogTest()
        switch trouble {
        case .cantBeOpened: test.failToOpen(.failed(code: "14"), .failed(code: "14"), .failed(code: "14"))
        case .cantBeWritten: test.first.setError(.failed(code: "13"))
        case .isDamaged: test.first.setError(.damaged)
        // Never let go before the job is over.
        case .hangs: test.store.hang()
        }
        let outcome = try await index(test.log)
        test.store.goOn()
        await test.log.waitUntilSaved()

        #expect(outcome.0 == expected.0)
        #expect(outcome.1 == expected.1)
        #expect(outcome.2 == expected.2)
    }
}
