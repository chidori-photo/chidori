import Synchronization
import ChidoriServices

/// The event log in memory. A test can let it hang or fail.
public final class FakeEventLogStore: EventLogStore {
    private struct State {
        var rows: [Int64: StoredEvent] = [:]
        var lastID: Int64 = 0
        var error: EventLogStoreError?
        var hangs = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var arrivals: [CheckedContinuation<Void, Never>] = []
        var saves = 0
        var isClosed = false
    }

    private let state = Mutex(State())

    public init() {}

    /// Everything in the log, the oldest first.
    public var events: [StoredEvent] { state.withLock { state in state.rows.sorted { $0.key < $1.key }.map(\.value) } }
    public var isClosed: Bool { state.withLock { $0.isClosed } }
    /// How many batches were saved.
    public var saveCount: Int { state.withLock { $0.saves } }

    /// Lets every call fail until it is set to nil.
    public func setError(_ error: EventLogStoreError?) { state.withLock { $0.error = error } }

    /// From now on, every call waits for `goOn`. No thread is held up.
    public func hang() { state.withLock { $0.hangs = true } }

    public func goOn() {
        let waiting = state.withLock { state in
            state.hangs = false
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }

    /// Returns once a call hangs.
    public func waitUntilItHangs() async {
        await withCheckedContinuation { continuation in
            let hangs = state.withLock { state in
                if state.waiting.isEmpty { state.arrivals.append(continuation) }
                return !state.waiting.isEmpty
            }
            if hangs { continuation.resume() }
        }
    }

    private func arrive() async throws {
        await withCheckedContinuation { continuation in
            let arrivals = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                guard state.hangs else { return [continuation] }
                state.waiting.append(continuation)
                defer { state.arrivals = [] }
                return state.arrivals
            }
            arrivals.forEach { $0.resume() }
        }
        if let error = state.withLock({ $0.isClosed ? .failed(code: "closed") : $0.error }) { throw error }
    }

    public func save(_ events: [EventToSave], removing ids: [Int64]) async throws -> [Int64] {
        try await arrive()
        return state.withLock { state in
            state.saves += 1
            for id in ids { state.rows[id] = nil }
            return events.map { new in
                if let id = new.id {
                    if state.rows[id] != nil { state.rows[id] = new.event }
                    return id
                }
                state.lastID += 1
                state.rows[state.lastID] = new.event
                return state.lastID
            }
        }
    }

    public func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow] {
        try await arrive()
        return state.withLock { state in
            state.rows.sorted { $0.key > $1.key }.map { EventLogRow(id: $0.key, event: $0.value) }
                .filter { $0.id < id ?? .max && query.fits(EventLogEntry($0)) }.prefix(limit).map(\.self)
        }
    }

    public func newest(kind: String, besides id: Int64?) async throws -> EventLogRow? {
        try await arrive()
        return state.withLock { state in
            state.rows.filter { $0.value.kind == kind && $0.key != id }.max { $0.key < $1.key }
                .map { EventLogRow(id: $0.key, event: $0.value) }
        }
    }

    public func count() async throws -> (entries: Int, newestID: Int64?) {
        try await arrive()
        return state.withLock { ($0.rows.count, $0.rows.keys.max()) }
    }

    public func interruptRunning(before run: Int64) async throws -> Int {
        try await arrive()
        return state.withLock { state in
            let left = state.rows.filter { $0.value.state == .running && $0.value.run < run }
            for id in left.keys { state.rows[id]?.state = .interrupted }
            return left.count
        }
    }

    public func cleanUp(lastBefore time: Int64, limit: Int, target: Int) async throws -> Int {
        try await arrive()
        return state.withLock { state in
            state.rows = state.rows.filter { $0.value.lastAt >= time }
            if state.rows.count > limit {
                let first = state.rows.sorted { ($0.value.severity, $0.key) < ($1.value.severity, $1.key) }
                for row in first.prefix(state.rows.count - target) { state.rows[row.key] = nil }
            }
            return state.rows.count
        }
    }

    public func close() async { state.withLock { $0.isClosed = true } }
}
