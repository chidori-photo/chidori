// Covers "Old entries go" in features/app/event-log.feature, and what EventLog needs of its file.
import Foundation
import Testing
import TestSupport
import ChidoriServices
import ChidoriPersistence

/// Both implementations of the port must behave the same.
enum EventLogStoreKind: CaseIterable, Sendable {
    case fake, grdb

    func with(_ body: (any EventLogStore) async throws -> Void) async throws {
        switch self {
        case .fake: try await body(FakeEventLogStore())
        case .grdb:
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("chidori-event-log-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try EventLogDatabase(directory: directory, replacing: false)
            try await body(store)
            await store.close()
        }
    }
}

private func event(
    _ start: Int64, to last: Int64? = nil, kind: String = "changes.labels", _ severity: EventSeverity = .routine,
    _ state: EventState = .done
) -> StoredEvent {
    StoredEvent(
        startedAt: start, endedAt: state == .running ? nil : last ?? start, lastAt: last ?? start, state: state,
        severity: severity, count: 2, run: 3, kind: kind, contents: #"{"photos":4}"#)
}

@Suite struct EventLogStoreContractTests {
    /// What a crash leaves: work that still says it runs, of an earlier run.
    @Test(arguments: EventLogStoreKind.allCases)
    func onlyRunningEntriesOfEarlierRunsBecomeInterrupted(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            func entry(_ state: EventState, run: Int64) -> StoredEvent {
                StoredEvent(
                    startedAt: 100, endedAt: state == .running ? nil : 200, lastAt: 200, state: state,
                    severity: .warning, count: 1, run: run, kind: "check.index", contents: "{}")
            }
            let events = [entry(.running, run: 2), entry(.done, run: 2), entry(.running, run: 3)]
            _ = try await store.save(events.map { EventToSave($0) })

            #expect(try await store.interruptRunning(before: 3) == 1)

            var expected = events
            expected[0].state = .interrupted
            let rows = try await store.rows(matching: EventQuery(), before: nil, limit: 100)
            #expect(rows.reversed().map(\.event) == expected)
        }
    }

    /// The log takes out an entry whose failure it counted in an earlier one.
    @Test(arguments: EventLogStoreKind.allCases)
    func removedEntriesAreGone(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            let events = (1...3).map { run in
                StoredEvent(startedAt: 100, endedAt: 200, lastAt: 200, run: run, kind: "backup.nas", contents: "{}")
            }
            let ids = try await store.save(events.map { EventToSave($0) })

            _ = try await store.save([], removing: [ids[1], 999])

            let rows = try await store.rows(matching: EventQuery(), before: nil, limit: 100)
            #expect(rows.map(\.id) == [ids[2], ids[0]])
        }
    }

    /// So that a failure finds the one before it, however much else was logged since.
    @Test(arguments: EventLogStoreKind.allCases)
    func theNewestEntryOfAKindIsFoundBehindAnyNumberOfOthers(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            func entry(_ kind: String) -> StoredEvent {
                StoredEvent(startedAt: 100, endedAt: 200, lastAt: 200, run: 1, kind: kind, contents: "{}")
            }
            let ids = try await store.save(
                ([entry("backup.nas"), entry("backup.nas")] + (1...100).map { _ in entry("backup.icloud") })
                    .map { EventToSave($0) })

            #expect(try await store.newest(kind: "backup.nas", besides: nil)?.id == ids[1])
            #expect(try await store.newest(kind: "backup.nas", besides: ids[1])?.id == ids[0])
            #expect(try await store.newest(kind: "check.index", besides: nil) == nil)
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func entriesComeBackAsTheyWereSavedTheNewestFirst(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            // The clock was set back between the first and the second.
            // The last state and the last two levels are of a newer version.
            let states = [.running, .done, .stopped, .failed, .interrupted, EventState(rawValue: "paused")]
            let events = states.map { event(500, to: 900, .error, $0) } + [
                event(100, .warning), event(100, EventSeverity(rawValue: 3)), event(100, EventSeverity(rawValue: -1)),
            ]
            let ids = try await store.save(events.map { EventToSave($0) })
            #expect(ids == ids.sorted() && Set(ids).count == events.count)
            let rows = try await store.rows(matching: EventQuery(), before: nil, limit: 100)
            #expect(rows == zip(ids, events).map { EventLogRow(id: $0, event: $1) }.reversed())
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func anEntryIsReplacedInItsPlace(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            let ids = try await store.save([EventToSave(event(1)), EventToSave(event(2))])
            let saved = try await store.save([EventToSave(id: ids[0], event(1, to: 9)), EventToSave(event(3))])
            #expect(saved.first == ids[0])
            let rows = try await store.rows(matching: EventQuery(), before: nil, limit: 100)
            #expect(rows.map(\.event) == [event(3), event(2), event(1, to: 9)])
        }
    }

    /// Not even an ID of an entry that is gone is used again, or a later version of it could
    /// replace another entry.
    @Test(arguments: EventLogStoreKind.allCases)
    func anEntryThatIsGoneStaysGone(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            let old = try await store.save([EventToSave(event(1))])
            #expect(try await store.cleanUp(lastBefore: 2, limit: 10, target: 10) == 0)
            let new = try await store.save([EventToSave(id: old[0], event(5)), EventToSave(event(6))])
            #expect(new[1] > old[0])
            #expect(try await store.rows(matching: EventQuery(), before: nil, limit: 9).map(\.event) == [event(6)])
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func theEntriesAreCounted(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            #expect(try await store.count() == (0, nil))
            let ids = try await store.save((1...7).map { EventToSave(event($0)) })
            _ = try await store.save([EventToSave(id: ids[2], event(3, to: 9))])
            _ = try await store.cleanUp(lastBefore: 3, limit: 9, target: 9)
            #expect(try await store.count() == (5, ids[6]))
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func aLongLogIsReadInParts(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            _ = try await store.save((1...7).map { EventToSave(event($0)) })
            var times: [Int64] = []
            var last: Int64?
            repeat {
                let rows = try await store.rows(matching: EventQuery(), before: last, limit: 3)
                times += rows.map(\.event.startedAt)
                last = rows.last?.id
            } while last != nil
            #expect(times == [7, 6, 5, 4, 3, 2, 1])
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func entriesAreFoundByCategoryAndSeverity(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            _ = try await store.save([
                event(1), event(2, .warning), event(3, .error), event(4, kind: "chidori.quit"),
                // Of a newer version, and one whose name only begins like a category.
                event(5, kind: "changes.something-new"), event(6, kind: "changesets.other"),
                event(7, EventSeverity(rawValue: 3)), event(8, EventSeverity(rawValue: -1)),
            ].map { EventToSave($0) })
            func times(_ query: EventQuery) async throws -> [Int64] {
                try await store.rows(matching: query, before: nil, limit: 100).map(\.event.startedAt)
            }
            #expect(try await times(EventQuery(categories: [.changes])) == [8, 7, 5, 3, 2, 1])
            #expect(try await times(EventQuery(categories: [.changes, .chidori])) == [8, 7, 5, 4, 3, 2, 1])
            #expect(try await times(EventQuery(leastSeverity: .warning)) == [7, 3, 2])
            #expect(try await times(EventQuery(leastSeverity: .error)) == [7, 3])
            #expect(try await times(EventQuery(categories: [.chidori], leastSeverity: .warning)) == [])
        }
    }

    /// What lasts longer is found at every time from its start to its end.
    @Test(arguments: EventLogStoreKind.allCases)
    func entriesAreFoundByTime(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            _ = try await store.save([
                event(10, to: 30), event(20), event(12, .routine, .running),
            ].map { EventToSave($0) })
            func times(from: Int64?, until: Int64?) async throws -> [Int64] {
                try await store.rows(matching: EventQuery(from: from, until: until), before: nil, limit: 100)
                    .map(\.event.startedAt)
            }
            #expect(try await times(from: 30, until: 40) == [12, 10])
            #expect(try await times(from: 31, until: nil) == [12])
            #expect(try await times(from: 20, until: 21) == [12, 20, 10])
            #expect(try await times(from: nil, until: 20) == [12, 10])
            #expect(try await times(from: nil, until: 10) == [])
        }
    }

    @Test(arguments: EventLogStoreKind.allCases)
    func oldEntriesGoFirstAndThenThoseThatMatterLeast(kind: EventLogStoreKind) async throws {
        try await kind.with { store in
            _ = try await store.save([
                event(1, .error), event(1, to: 10), event(11, .error), event(12, .warning), event(13), event(14),
            ].map { EventToSave($0) })
            func times() async throws -> [Int64] {
                try await store.rows(matching: EventQuery(), before: nil, limit: 9).map(\.event.startedAt).reversed()
            }
            #expect(try await store.cleanUp(lastBefore: 10, limit: 5, target: 1) == 5)
            #expect(try await times() == [1, 11, 12, 13, 14])
            #expect(try await store.cleanUp(lastBefore: 10, limit: 4, target: 3) == 3)
            #expect(try await times() == [11, 12, 14])
            #expect(try await store.cleanUp(lastBefore: 10, limit: 1, target: 1) == 1)
            #expect(try await times() == [11])
        }
    }
}
