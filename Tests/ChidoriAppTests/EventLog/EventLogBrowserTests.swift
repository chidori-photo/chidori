// Covers features/app/find-in-event-log.feature: searching, and entries that come meanwhile.
import Foundation
import Synchronization
import Testing
import TestSupport
import ChidoriServices
@testable import ChidoriApp

private let texts = EventLogText(labels: .colors)

private func missing(_ count: Int) -> LoggedEvent { .entriesMissing(MissingEntries(count: count)) }

/// Its text has the number.
private func shown(_ id: Int64, _ count: Int = 1) -> ShownEvent {
    ShownEvent(EventLogEntry(id: id, missing(count)), texts: texts)
}

@Suite struct FoundEventsTests {
    @Test func partsAndNewsComeTogetherInTheOrderOfTheEntries() {
        var found = FoundEvents()
        // Newer than all that the search finds, although it comes first.
        found.hear(shown(10), id: 10)
        #expect(found.events.isEmpty)
        found.add([shown(9), shown(7)], downTo: 6)
        #expect(found.events.map(\.id) == [10, 9, 7])
        // It is older than what was looked at so far, and the search finds what it was before.
        found.hear(shown(3, 5), id: 3)
        // This one no longer fits, and this one does now.
        found.hear(nil, id: 9)
        found.hear(shown(8), id: 8)
        #expect(found.events.map(\.id) == [10, 8, 7])
        #expect(!found.isComplete)
        found.add([shown(4), shown(3)], downTo: nil)
        #expect(found.events == [shown(10), shown(8), shown(7), shown(4), shown(3, 5)])
        #expect(found.isComplete)
        found.hear(shown(11), id: 11)
        found.hear(shown(7, 2), id: 7)
        #expect(found.events.first == shown(11) && found.events[3] == shown(7, 2))
    }

    /// In every order, the end is the same as if everything had been there from the start.
    @Test(arguments: 1...50 as ClosedRange<UInt64>)
    func whateverComesFirstTheResultIsTheSame(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        // What the log has, and whether each entry fits.
        var log: [Int64: Int?] = Dictionary(uniqueKeysWithValues: (1...20).map { ($0, Bool.random(using: &random) ? 1 : nil) })
        var found = FoundEvents()
        var newest: Int64 = 20
        var next: Int64? = .max
        while let last = next {
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                let isNew = Bool.random(using: &random)
                if isNew { newest += 1 }
                let id = isNew ? newest : Int64.random(in: 1...newest, using: &random)
                let value: Int? = Bool.random(using: &random) ? Int.random(in: 2...9, using: &random) : nil
                log[id] = .some(value)
                found.hear(value.map { shown(id, $0) }, id: id)
            }
            let part = log.keys.filter { $0 < last }.sorted(by: >).prefix(4)
            next = part.count < 4 ? nil : part.last
            found.add(part.compactMap { id in log[id].flatMap(\.self).map { shown(id, $0) } }, downTo: next)
        }
        #expect(found.events == log.sorted { $0.key > $1.key }.compactMap { id, count in count.map { shown(id, $0) } })
    }
}

private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

@MainActor
@Suite struct EventLogBrowserTests {
    private let store = FakeEventLogStore()
    private let log: EventLog
    private let browser: EventLogBrowser

    init() {
        let store = store
        log = EventLog(clock: FakeClock(), failed: { _ in }, openStore: { _ in store })
        browser = EventLogBrowser(log: log, texts: texts)
    }

    /// More than the first two parts of a search.
    private func fill() async throws {
        _ = try await store.save((1...2_500).map { count in
            EventToSave(StoredEvent(
                startedAt: 1, endedAt: 1, lastAt: 1, severity: .warning, run: 1, kind: "chidori.entries-missing",
                contents: #"{"count":\#(count)}"#))
        })
    }

    /// Runs `body` while the window is open.
    private func whileOpen(_ body: () async throws -> Void) async rethrows {
        let window = Task { await browser.follow() }
        await waitUntil { browser.isComplete }
        defer { window.cancel() }
        try await body()
    }

    @Test func allEntriesAreShownAndNewOnesComeAtTheTop() async throws {
        try await fill()
        let count = store.events.count
        await whileOpen {
            #expect(browser.events.count == count)
            #expect(browser.events.map(\.id) == browser.events.map(\.id).sorted(by: >))
            let newest = browser.events.first?.id ?? 0
            log.record(.quit)
            await waitUntil { browser.events.count == count + 1 }
            #expect(browser.events.first?.id == newest + 1)
            // It doesn't fit, so it must not come.
            browser.filter.search = "Quit"
            await waitUntil { browser.isComplete && browser.events.count == 1 }
            log.record(missing(3))
            log.record(.quit)
            await waitUntil { browser.events.count == 2 }
            #expect(browser.events.allSatisfy { $0.text == "Quit chidori." })
            browser.reset()
            await waitUntil { browser.isComplete && browser.events.count == count + 3 }
        }
    }

    @Test func anEntryThatGrowsStaysInItsPlace() async throws {
        let growing = GrowingChange(view: .folder(1), itemIDs: [1], folder: nil)
        let rated = LoggedEvent.ratings(ChangedPhotos(
            action: nil, photoCount: 1, folder: nil, firstChange: 1, lastChange: 1))
        log.record(rated, growing: growing)
        log.record(.quit)
        await log.waitUntilSaved()
        await whileOpen {
            log.record(rated, growing: GrowingChange(view: .folder(1), itemIDs: [2], folder: nil))
            await waitUntil { browser.events.last?.text == "Rated 2 photos." }
            #expect(browser.events.map(\.text) == ["Quit chidori.", "Rated 2 photos."])
        }
    }

    /// The answer to the first letter comes last, and isn't wanted anymore.
    @Test func onlyTheNewestSearchCounts() async throws {
        log.record(.quit)
        log.record(missing(3))
        await log.waitUntilSaved()
        await whileOpen {
            store.hang()
            browser.filter.search = "Q"
            await store.waitUntilItHangs()
            #expect(browser.events.count == 2, "the table isn't empty meanwhile")
            browser.filter.search = "3 entries"
            store.goOn()
            await waitUntil { browser.isComplete }
            #expect(browser.events.map(\.text) == ["3 entries are missing, because they couldn't be saved."])
        }
    }

    /// Reading everything again takes a while. With only its first part, what the user reads would be gone.
    @Test func whenOldEntriesGoTheOthersStayInView() async throws {
        try await fill()
        try await whileOpen {
            #expect(browser.events.count == 2_500)
            _ = try await store.cleanUp(lastBefore: 0, limit: 2_400, target: 2_400)
            var counts: Set<Int> = []
            // The first event makes the log clean up, and that is news.
            log.record(.quit)
            await waitUntil {
                counts.insert(browser.events.count)
                return browser.isComplete && browser.events.count == 2_401
            }
            #expect(counts.allSatisfy { $0 >= 2_401 }, "never only a part")
            await waitUntil { browser.total == 2_401 }
        }
    }

    /// Whatever is filtered, and whatever comes or goes meanwhile.
    @Test func theNumberOfAllEntriesIsKnown() async throws {
        try await fill()
        await whileOpen {
            await waitUntil { browser.total == 2_500 }
            browser.filter.search = "Quit"
            log.record(.quit)
            log.record(missing(3))
            await waitUntil { browser.total == 2_502 }
        }
        _ = try await store.cleanUp(lastBefore: 0, limit: 2_000, target: 2_000)
        await whileOpen { await waitUntil { browser.total == 2_000 } }
    }

    @Test func aWindowThatIsOpenedAgainAtOnceShowsEverything() async throws {
        try await fill()
        let first = Task { await browser.follow() }
        await waitUntil { browser.isComplete }
        store.hang()
        let second = Task { await browser.follow() }
        defer { second.cancel() }
        await store.waitUntilItHangs()
        first.cancel()
        await first.value
        store.goOn()
        await waitUntil { browser.isComplete && browser.events.count == 2_500 }
        browser.filter.search = "Quit"
        await waitUntil { browser.isComplete && browser.events.isEmpty }
    }

    /// What was today is yesterday then, also for the filter.
    @Test func midnightChangesTheDays() async throws {
        let clock = Mutex(Date(timeIntervalSince1970: 1_798_500_000))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let browser = EventLogBrowser(log: log, texts: texts, now: { clock.withLock(\.self) }, calendar: calendar)
        let today = browser.today
        _ = try await store.save([EventToSave(StoredEvent(
            startedAt: 1_798_500_000_000, endedAt: 1_798_500_000_000, lastAt: 1_798_500_000_000, run: 1,
            kind: "chidori.quit", contents: "{}"))])
        browser.filter.when = .today
        let window = Task { await browser.follow() }
        defer { window.cancel() }
        await waitUntil { browser.isComplete && browser.events.count == 1 }
        browser.dayMayHaveChanged()
        #expect(browser.today == today && browser.events.count == 1)
        clock.withLock { $0 += 24 * 60 * 60 }
        browser.dayMayHaveChanged()
        #expect(browser.today == today + 24 * 60 * 60)
        await waitUntil { browser.isComplete && browser.events.isEmpty }
    }

    @Test func aLogThatCantBeReadSaysSoUntilItCan() async throws {
        log.record(.quit)
        await log.waitUntilSaved()
        await whileOpen {
            store.setError(.failed(code: "SQLite 10"))
            browser.tryAgain()
            await waitUntil { browser.isUnreadable }
            store.setError(nil)
            browser.tryAgain()
            await waitUntil { browser.isComplete }
            #expect(!browser.isUnreadable && browser.events.count == 1)
        }
    }
}
