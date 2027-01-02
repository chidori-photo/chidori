// Covers features/app/event-log.feature: opening and quitting, more than the log can save, damage and
// old entries.
import Synchronization
import Testing
import TestSupport
@testable import ChidoriServices

private let day: Int64 = 24 * 60 * 60 * 1_000

/// A log with made-up files, which the test can damage, hold up or make fail.
struct LogTest: Sendable {
    /// What opening the file did, one after the other.
    private final class Files: Sendable {
        let stores: Mutex<[FakeEventLogStore]>
        let openings = Mutex<[Bool]>([])
        let errors = Mutex<[EventLogStoreError]>([])
        let failures = Mutex<[EventLogStoreError]>([])
        init(_ store: FakeEventLogStore) { stores = Mutex([store]) }
    }

    let clock = FakeClock(1_000 * day)
    let first: FakeEventLogStore
    private let files: Files
    let log: EventLog

    init(
        _ store: FakeEventLogStore = FakeEventLogStore(), limits: EventLog.Limits = .init(),
        pauseBetweenCleanUps: @escaping @Sendable () async throws -> Void = { throw CancellationError() }
    ) {
        first = store
        let files = Files(store)
        self.files = files
        log = EventLog(
            clock: clock, limits: limits, pauseBetweenCleanUps: pauseBetweenCleanUps,
            failed: { error in files.failures.withLock { $0.append(error as? EventLogStoreError ?? .failed(code: "?")) } },
            openStore: { replacing in
                files.openings.withLock { $0.append(replacing) }
                if let error = files.errors.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw error }
                return files.stores.withLock { stores in
                    if replacing { stores.append(FakeEventLogStore()) }
                    return stores[stores.count - 1]
                }
            })
    }

    /// Whether each file that was opened was to replace one.
    var openings: [Bool] { files.openings.withLock { $0 } }
    /// What the log told macOS.
    var failures: [EventLogStoreError] { files.failures.withLock { $0 } }
    /// The file that is in use now.
    var store: FakeEventLogStore { files.stores.withLock { $0[$0.count - 1] } }

    /// The next openings fail with these errors, one each.
    func failToOpen(_ errors: EventLogStoreError...) { files.errors.withLock { $0 = errors } }

    /// All events, the oldest first.
    func events() async -> [LoggedEvent?] {
        await log.waitUntilSaved()
        return store.events.map { EventLogEntry(EventLogRow(id: 1, event: $0)).event }
    }

    static func start(_ version: String?, from: String? = nil) -> LoggedEvent {
        .opened(ChidoriStart(version: version, catalogNumber: 16, updatedFrom: from))
    }

    static func labels(_ change: Int) -> LoggedEvent {
        .labels(ChangedPhotos(
            action: LoggedAction(.setLabel(.red)), photoCount: 1, folder: nil, firstChange: change, lastChange: change))
    }
}

@Suite struct EventLogTests {
    // MARK: - Opening and quitting

    @Test func openingAndQuittingAreEntriesWithTheirTimes() async throws {
        let test = LogTest()
        test.log.record(LogTest.start("0.3.0"))
        await test.log.waitUntilSaved()
        test.clock.advance(by: 5_000)
        test.log.record(.quit)
        #expect(await test.events() == [LogTest.start("0.3.0"), .quit])
        #expect(test.store.events.map(\.startedAt) == [1_000 * day, 1_000 * day + 5_000])
        #expect(test.store.events.map(\.run) == [1, 1])
        #expect(test.store.events.allSatisfy { $0.state == .done && $0.endedAt == $0.startedAt && $0.count == 1 })
        #expect(test.failures.isEmpty)
    }

    @Test func theFirstStartOfANewVersionSaysWhichOneWasBefore() async throws {
        let store = FakeEventLogStore()
        for version in ["0.2.2", "0.3.0", "0.3.0"] {
            let test = LogTest(store)
            test.log.record(LogTest.start(version))
            // What comes between doesn't matter, however much it is.
            for change in 1...3 { test.log.record(LogTest.labels(change)) }
            test.log.record(.entriesMissing(MissingEntries(count: 1)))
            test.log.record(.quit)
            await test.log.waitUntilSaved()
        }
        let starts = store.events.filter { $0.kind == "chidori.opened" }
            .map { EventLogEntry(EventLogRow(id: 1, event: $0)).event }
        #expect(starts == [LogTest.start("0.2.2"), LogTest.start("0.3.0", from: "0.2.2"), LogTest.start("0.3.0")])
        #expect(!store.events.contains { $0.kind == "chidori.not-quit" })
        #expect(store.events.map(\.run).last == 3)
    }

    @Test func aStartWithoutAQuitBeforeItSaysSo() async throws {
        let store = FakeEventLogStore()
        let crashed = LogTest(store)
        crashed.log.record(LogTest.start("0.2.2"))
        crashed.log.record(.quit)
        await crashed.log.waitUntilSaved()

        let second = LogTest(store)
        second.log.record(LogTest.start("0.2.2"))
        await second.log.waitUntilSaved()
        // The entry that is heard of last isn't the newest one.
        let growing = GrowingChange(view: .folder(1), itemIDs: [1], folder: nil)
        second.log.record(LogTest.labels(1), growing: growing)
        second.log.record(.ratings(ChangedPhotos(
            action: nil, photoCount: 1, folder: nil, firstChange: 2, lastChange: 2)))
        second.clock.advance(by: 7_000)
        second.log.record(LogTest.labels(3), growing: growing)
        await second.log.waitUntilSaved()

        let third = LogTest(store)
        third.clock.advance(by: day)
        third.log.record(LogTest.start("0.3.0"))
        #expect(await third.events().suffix(2) == [
            .notQuit(UnfinishedRun(lastHeardOf: 1_000 * day + 7_000)), LogTest.start("0.3.0", from: "0.2.2"),
        ])
        #expect(store.events.filter { $0.severity == .warning }.map(\.kind) == ["chidori.not-quit"])
        #expect(store.events.suffix(2).map(\.run) == [3, 3])
    }

    // MARK: - Trouble

    @Test func whateverWaitsIsSavedInItsOrder() async throws {
        let test = LogTest()
        test.first.hang()
        for change in 1...20 { test.log.record(LogTest.labels(change)) }
        await test.first.waitUntilItHangs()
        for change in 21...40 { test.log.record(LogTest.labels(change)) }
        #expect(test.first.events.isEmpty)
        test.first.goOn()
        #expect(await test.events() == (1...40).map(LogTest.labels))
    }

    /// The first event is being saved already, so three can wait.
    @Test func moreThanCanWaitIsCountedAndWarningsAreKept() async throws {
        let test = LogTest(limits: .init(waitingEvents: 3))
        test.first.hang()
        test.log.record(LogTest.labels(0))
        await test.first.waitUntilItHangs()
        for change in 1...5 { test.log.record(LogTest.labels(change)) }
        let warning = LoggedEvent.notQuit(UnfinishedRun(lastHeardOf: 1))
        for _ in 1...2 { test.log.record(warning) }
        test.log.record(LogTest.labels(6))
        test.first.goOn()
        #expect(await test.events() == [
            LogTest.labels(0), LogTest.labels(3), warning, warning, .entriesMissing(MissingEntries(count: 5)),
        ])
        test.log.record(LogTest.labels(7))
        #expect(await test.events().last == LogTest.labels(7), "it says so only once")
    }

    @Test func whatCantBeSavedIsCountedAndNotTriedAgain() async throws {
        let test = LogTest()
        test.log.record(LogTest.labels(1))
        await test.log.waitUntilSaved()
        test.first.setError(.failed(code: "SQLite 13"))
        for change in 2...3 {
            test.log.record(LogTest.labels(change))
            await test.log.waitUntilSaved()
        }
        #expect(test.failures == [.failed(code: "SQLite 13"), .failed(code: "SQLite 13")])
        test.first.setError(nil)
        test.log.record(LogTest.labels(4))
        #expect(await test.events() == [
            LogTest.labels(1), LogTest.labels(4), .entriesMissing(MissingEntries(count: 2)),
        ])
        #expect(test.openings == [false], "the file isn't replaced for that")
    }

    /// Or its entry would say that it runs, and after the next start that it was interrupted.
    @Test func theEndOfWorkThatCantBeSavedGoesWithTheNextBatch() async throws {
        let test = LogTest()
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.first.setError(.failed(code: "SQLite 13"))
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))
        await test.log.waitUntilSaved()
        test.clock.advance(by: 5_000)
        test.log.record(LogTest.labels(1))
        await test.log.waitUntilSaved()
        #expect(test.first.events.map(\.state) == [.running], "it is kept, also if it fails again")

        test.first.setError(nil)
        test.log.record(LogTest.labels(2))

        #expect(await test.events() == [
            .indexJob(LoggedIndexJob(folderCount: 1)), LogTest.labels(2), .entriesMissing(MissingEntries(count: 1)),
        ])
        #expect(test.store.events.map(\.state) == [.done, .done, .done])
    }

    /// Or a disk that is full for long would have more of them kept with each piece of work.
    @Test func theEndOfWorkThatHasNoEntryIsNotKept() async throws {
        let test = LogTest()
        test.log.record(LogTest.labels(1))
        await test.log.waitUntilSaved()
        test.first.setError(.failed(code: "SQLite 13"))
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))
        await test.log.waitUntilSaved()
        test.first.setError(nil)
        test.log.record(LogTest.labels(2))

        #expect(await test.events() == [
            LogTest.labels(1), LogTest.labels(2), .entriesMissing(MissingEntries(count: 1)),
        ])
    }

    /// The end makes the entry then, so none is missing.
    @Test func aStartThatCantBeSavedIsNotCountedAsAMissingEntry() async throws {
        let test = LogTest()
        test.first.setError(.failed(code: "SQLite 13"))
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.first.setError(nil)
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))

        #expect(await test.events() == [.indexJob(LoggedIndexJob(folderCount: 1))])
    }

    @Test func aStartThatDoesntFitIsNotCountedAsAMissingEntry() async throws {
        let test = LogTest(limits: .init(waitingEvents: 2))
        test.first.hang()
        test.log.record(LogTest.labels(0))
        await test.first.waitUntilItHangs()
        for change in 1...2 { test.log.record(LogTest.labels(change)) }
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        test.first.goOn()
        await test.log.waitUntilSaved()
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))

        #expect(await test.events() == [
            LogTest.labels(0), LogTest.labels(1), LogTest.labels(2), .indexJob(LoggedIndexJob(folderCount: 1)),
        ])
    }

    @Test func anEndThatWaitsAndMakesRoomForAWarningIsKept() async throws {
        let test = LogTest(limits: .init(waitingEvents: 2))
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.first.hang()
        test.log.record(LogTest.labels(0))
        await test.first.waitUntilItHangs()
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))
        test.log.record(LogTest.labels(1))
        let warning = LoggedEvent.notQuit(UnfinishedRun(lastHeardOf: 1))
        test.log.record(warning)
        test.first.goOn()

        #expect(await test.events() == [
            .indexJob(LoggedIndexJob(folderCount: 1)), LogTest.labels(0), LogTest.labels(1), warning,
        ])
        #expect(test.store.events.first?.state == .done)
    }

    @Test func theEndOfWorkIsKeptWhenNothingMoreCanWait() async throws {
        let test = LogTest(limits: .init(waitingEvents: 2))
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.first.hang()
        test.log.record(LogTest.labels(0))
        await test.first.waitUntilItHangs()
        for change in 1...2 { test.log.record(LogTest.labels(change)) }
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 1)))
        test.first.goOn()

        #expect(await test.events() == [
            .indexJob(LoggedIndexJob(folderCount: 1)), LogTest.labels(0), LogTest.labels(1), LogTest.labels(2),
        ])
        #expect(test.store.events.first?.state == .done)
    }

    /// As a backup that tells which part it does. Its entry is there, and its end brings it up to date.
    @Test func aChangeOfRunningWorkThatCantBeSavedIsNotCountedAndItsEndIsStillKept() async throws {
        let test = LogTest(limits: .init(waitingEvents: 2))
        let work = test.log.begin(.indexJob(LoggedIndexJob()))
        await test.log.waitUntilSaved()
        test.first.setError(.failed(code: "SQLite 13"))
        test.log.update(work, .indexJob(LoggedIndexJob(folderCount: 1)))
        await test.log.waitUntilSaved()
        test.first.setError(nil)
        test.first.hang()
        test.log.record(LogTest.labels(0))
        await test.first.waitUntilItHangs()
        for change in 1...2 { test.log.record(LogTest.labels(change)) }
        test.log.end(work, .done, .indexJob(LoggedIndexJob(folderCount: 2)))
        test.first.goOn()

        #expect(await test.events() == [
            .indexJob(LoggedIndexJob(folderCount: 2)), LogTest.labels(0), LogTest.labels(1), LogTest.labels(2),
        ])
        #expect(test.store.events.first?.state == .done)
    }

    @Test func aLogThatCouldNotBeOpenedIsTriedAgainWithTheNextEvent() async throws {
        let test = LogTest()
        test.failToOpen(.failed(code: "SQLite 14"))
        test.log.record(LogTest.start("0.3.0"))
        await test.log.waitUntilSaved()
        test.log.record(.quit)
        #expect(await test.events() == [.quit, .entriesMissing(MissingEntries(count: 1))])
        #expect(test.openings == [false, false])
    }

    // MARK: - Damage

    @Test(arguments: ["at the start", "later", "while reading"])
    func aDamagedLogIsReplacedAndSaysSo(when: String) async throws {
        let test = LogTest()
        let label = LogTest.labels(1)
        if when == "at the start" {
            test.failToOpen(.damaged)
        } else {
            test.log.record(LogTest.start("0.3.0"))
            await test.log.waitUntilSaved()
            test.first.setError(.damaged)
        }
        if when == "while reading" {
            #expect(try await test.log.entries(limit: 10).isEmpty)
        }
        test.log.record(label)
        #expect(await test.events() == [.entriesMissing(MissingEntries(count: nil)), label])
        #expect(test.openings == [false, true])
        #expect(test.first.isClosed == (when != "at the start"), "or it could still change files of the new one")
        #expect(test.failures.isEmpty)
        // The run goes on.
        #expect(Set(test.store.events.map(\.run)) == [1])

        // A disk that destroys each file must not keep chidori busy.
        test.store.setError(.damaged)
        for _ in 1...2 {
            test.log.record(label)
            await test.log.waitUntilSaved()
        }
        #expect(test.openings == [false, true])
        #expect(test.failures == [.damaged, .damaged])
    }

    /// The entry that grew is in the old file. Its ID belongs to another one in the new file.
    @Test func whatGrewInADamagedLogBeginsAgain() async throws {
        let test = LogTest()
        let growing = GrowingChange(view: .folder(1), itemIDs: [1], folder: nil)
        test.log.record(LogTest.labels(1), growing: growing)
        await test.log.waitUntilSaved()
        test.first.setError(.damaged)
        test.log.record(LogTest.labels(2), growing: growing)
        await test.log.waitUntilSaved()
        test.log.record(.quit)
        #expect(await test.events() == [.entriesMissing(MissingEntries(count: nil)), LogTest.labels(2), .quit])
    }

    // MARK: - Old entries

    @Test func oldEntriesGoAtTheStartAndOnceADay() async throws {
        let store = FakeEventLogStore()
        let old = StoredEvent(
            startedAt: 820 * day - 1, endedAt: 820 * day - 1, lastAt: 820 * day - 1, run: 1,
            kind: "chidori.quit", contents: "{}")
        let kept = StoredEvent(
            startedAt: 820 * day - 1, endedAt: 820 * day, lastAt: 820 * day, run: 1, kind: "chidori.quit", contents: "{}")
        _ = try await store.save([EventToSave(old), EventToSave(kept)])
        let (nextDay, dayCame) = AsyncStream.makeStream(of: Void.self)
        let test = LogTest(store, pauseBetweenCleanUps: {
            for await _ in nextDay { return }
            throw CancellationError()
        })
        test.log.record(.quit)
        #expect(await test.events().count == 2)
        #expect(store.events.first == kept)

        test.clock.advance(by: day)
        dayCame.yield()
        try await waitUntil { store.events.count <= 1 }
        #expect(store.events.map(\.startedAt) == [1_000 * day])
        dayCame.finish()
    }

    @Test func theLimitHoldsHoweverManyEntriesCome() async throws {
        let test = LogTest(limits: .init(entries: 10, entriesAfterCleanUp: 6))
        test.log.record(.entriesMissing(MissingEntries(count: 1)))
        for change in 1...40 {
            test.log.record(LogTest.labels(change))
            await test.log.waitUntilSaved()
            #expect(test.store.events.count <= 10)
        }
        let events = await test.events()
        #expect(events.first == .entriesMissing(MissingEntries(count: 1)), "warnings go last")
        #expect(events.last == LogTest.labels(40))
        #expect(events.count > 5)
    }
}
