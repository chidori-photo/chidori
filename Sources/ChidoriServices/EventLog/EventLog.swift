import ChidoriDomain
import Dispatch

/// Remembers what chidori did and what the user changed (decision 0030, system invariant S10).
///
/// It only watches. Whoever tells it something goes on at once and never learns whether it was
/// saved, because nothing may depend on that. The actor saves what waits, in batches, one after the
/// other.
public actor EventLog {
    /// What someone who shows the entries has to know.
    public enum News: Equatable, Sendable {
        /// New entries, and new versions of some that were there.
        case saved([EventLogEntry])
        /// Old entries went, entries changed that aren't told one by one, or a new file began.
        case removed
    }

    /// Only tests choose others.
    public struct Limits: Sendable {
        /// In milliseconds, as the times of the entries.
        public var age: Int64
        public var entries: Int
        /// How many are left if there were more, so that not each new entry removes one.
        public var entriesAfterCleanUp: Int
        /// The longest pause between two changes that are one entry, in milliseconds.
        public var pause: Int64
        public var waitingEvents: Int
        /// How long after it last happened the same failure still counts up in its entry, in
        /// milliseconds.
        public var repeatWithin: Int64

        public init(
            age: Int64 = 180 * 24 * 60 * 60 * 1_000, entries: Int = 50_000, entriesAfterCleanUp: Int = 45_000,
            pause: Int64 = 5 * 60 * 1_000, waitingEvents: Int = 1_000, repeatWithin: Int64 = 24 * 60 * 60 * 1_000
        ) {
            self.age = age
            self.entries = entries
            self.entriesAfterCleanUp = entriesAfterCleanUp
            self.pause = pause
            self.waitingEvents = waitingEvents
            self.repeatWithin = repeatWithin
        }
    }

    /// Opens the file, or makes one if there is none. With `replacing`, it first deletes the one that
    /// is there, because it is damaged.
    public typealias Opener = @Sendable (_ replacing: Bool) async throws -> any EventLogStore

    private let openStore: Opener
    private let clock: any CatalogClock
    private let limits: Limits
    private let pauseBetweenCleanUps: @Sendable () async throws -> Void
    private let failed: @Sendable (any Error) -> Void
    private let queue: EventQueue

    private var opening: Task<any EventLogStore, any Error>?
    /// How many files were damaged. Only one is replaced until the next start, or a disk that
    /// destroys each of them would keep chidori busy.
    private var damagedFiles = 0
    /// Whether the next batch has to say that the earlier entries are gone.
    private var lostEarlierEntries = false
    /// Counted up with each start, or nil before the file was read.
    private var run: Int64?
    /// Nil until the first clean-up.
    private var entryCount: Int?
    private var growing = GrowingEntries()
    /// The IDs of the entries of work that runs, by the number of the work. Only in memory.
    private var works: [Int: Int64] = [:]
    private var dailyCleanUp: Task<Void, Never>?
    private var listeners: [Int: AsyncStream<News>.Continuation] = [:]
    private var listenerCount = 0

    /// - Parameter failed: Called when the log itself doesn't work, for the log of macOS.
    public init(
        clock: any CatalogClock, limits: Limits = Limits(),
        pauseBetweenCleanUps: @escaping @Sendable () async throws -> Void = {
            try await Task.sleep(for: .seconds(24 * 60 * 60))
        },
        failed: @escaping @Sendable (any Error) -> Void, openStore: @escaping Opener
    ) {
        self.clock = clock
        self.limits = limits
        self.pauseBetweenCleanUps = pauseBetweenCleanUps
        self.failed = failed
        self.openStore = openStore
        queue = EventQueue(limit: limits.waitingEvents)
    }

    deinit { dailyCleanUp?.cancel() }

    /// Notes an event. Tell it only what has happened already.
    ///
    /// - Parameter growing: If the event can be one entry with those before it.
    public nonisolated func record(_ event: LoggedEvent, growing: GrowingChange? = nil) {
        add(WaitingEvent(event: event, time: clock.nowMilliseconds(), growing: growing))
    }

    private nonisolated func add(_ event: WaitingEvent) {
        if queue.add(event) {
            // Not a low priority: quitting waits for it, and it takes milliseconds.
            Task(priority: .medium) { await saveWaiting() }
        }
    }

    /// Notes that work began. Its entry says that it runs until `end`, or, if chidori ends before
    /// that, until the next start, which makes it say that it was interrupted.
    public nonisolated func begin(_ event: LoggedEvent) -> LoggedWork {
        let work = LoggedWork(number: queue.nextWorkNumber(), startedAt: clock.nowMilliseconds())
        add(WaitingEvent(event: event, time: work.startedAt, work: WorkState(work: work, state: .running)))
        return work
    }

    /// Replaces the entry with what the work does now.
    public nonisolated func update(_ work: LoggedWork, _ event: LoggedEvent) {
        add(WaitingEvent(event: event, time: clock.nowMilliseconds(), work: WorkState(work: work, state: .running)))
    }

    /// Replaces the entry with how the work ended.
    public nonisolated func end(_ work: LoggedWork, _ state: EventState, _ event: LoggedEvent) {
        add(WaitingEvent(event: event, time: clock.nowMilliseconds(), work: WorkState(work: work, state: state)))
    }

    /// Notes that chidori quits, and holds up this thread until everything is saved, but no longer
    /// than `limit`.
    ///
    /// Only for the very end, when nothing else may happen anymore (`LibraryAppDelegate`).
    public nonisolated func finish(within limit: DispatchTimeInterval) {
        record(.quit)
        let saved = DispatchSemaphore(value: 0)
        queue.whenSaved { saved.signal() }
        _ = saved.wait(timeout: .now() + limit)
    }

    /// Returns once nothing waits to be saved.
    public nonisolated func waitUntilSaved() async {
        await withCheckedContinuation { continuation in
            queue.whenSaved { continuation.resume() }
        }
    }

    /// The newest entries that fit, the newest first, at most `limit`.
    ///
    /// `nonisolated`, so that making entries of many rows doesn't hold up what waits to be saved.
    ///
    /// - Parameter id: Only older entries than this one.
    public nonisolated func entries(
        matching query: EventQuery = EventQuery(), before id: Int64? = nil, limit: Int
    ) async throws -> [EventLogEntry] {
        try await rows(matching: query, before: id, limit: limit).map(EventLogEntry.init)
    }

    /// The same as they are in the file, for whoever makes entries of very many at once.
    public func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow] {
        try await withStore { try await $0.rows(matching: query, before: id, limit: limit) }
    }

    /// How many entries there are, and the ID of the newest one, or nil if there is none.
    public func count() async throws -> (entries: Int, newestID: Int64?) {
        try await withStore { try await $0.count() }
    }

    /// Everything that is saved or removed from now on, until the task that listens is canceled.
    public func news() -> AsyncStream<News> {
        listenerCount += 1
        let id = listenerCount
        let (news, listener) = AsyncStream.makeStream(of: News.self)
        listeners[id] = listener
        listener.onTermination = { [weak self] _ in
            Task { await self?.forgetListener(id) }
        }
        return news
    }

    private func forgetListener(_ id: Int) { listeners[id] = nil }

    private func tell(_ news: News) { listeners.values.forEach { $0.yield(news) } }

    // MARK: - Saving

    private func saveWaiting() async {
        while let (events, missing) = queue.takeAll() {
            do {
                try await withStore { try await self.save(events, missing: missing, in: $0) }
            } catch {
                // Nothing is tried again at once: if the disk is full, that would go on without end.
                queue.notSaved(events, missing: missing, entries: Set(works.keys))
                growing = GrowingEntries()
                failed(error)
                continue
            }
            if entryCount.map({ $0 > limits.entries }) ?? true {
                await cleanUp()
            }
        }
    }

    private func save(_ events: [WaitingEvent], missing: Int, in store: any EventLogStore) async throws {
        let run = try await currentRun(in: store)
        let file = damagedFiles
        var batch = EventBatch(run: run, growing: growing, works: works, pause: limits.pause)
        if lostEarlierEntries, let first = events.first {
            try batch.add(.entriesMissing(MissingEntries(count: nil)), at: first.time)
        }
        // Entries of failures that are counted in an earlier one.
        var counted: [Int64] = []
        for waiting in events {
            if case .opened(var start) = waiting.event {
                if let last = try await lastStart(before: run, in: store) {
                    if let lastHeardOf = last.lastHeardOf {
                        try batch.add(.notQuit(UnfinishedRun(lastHeardOf: lastHeardOf)), at: waiting.time)
                    }
                    if last.version != start.version { start.updatedFrom = last.version }
                }
                try batch.add(.opened(start), at: waiting.time)
            } else if let work = waiting.work {
                if let earlier = try await sameFailure(as: waiting, of: work, in: batch, store) {
                    if let id = try batch.count(waiting.event, at: waiting.time, as: work, in: earlier) {
                        counted.append(id)
                    }
                } else {
                    try batch.add(waiting.event, at: waiting.time, as: work)
                }
            } else {
                try batch.add(waiting.event, at: waiting.time, growing: waiting.growing)
            }
        }
        if missing > 0, let last = events.last {
            try batch.add(.entriesMissing(MissingEntries(count: missing)), at: last.time)
        }
        let ids = try await store.save(batch.events)
        // Meanwhile, someone who read can have found damage. The IDs are those of the old file then.
        guard file == damagedFiles else { return }
        lostEarlierEntries = false
        growing = batch.growing(savedAs: ids)
        works = batch.works(savedAs: ids)
        entryCount? += batch.newCount
        if !counted.isEmpty {
            do {
                try await store.remove(counted)
                entryCount? -= counted.count
            } catch {
                // The rest is saved. The entry stays, and the next start says it was interrupted.
                failed(error)
            }
            tell(.removed)
        } else if !listeners.isEmpty {
            tell(.saved(zip(ids, batch.events).map { EventLogEntry(EventLogRow(id: $0, event: $1.event)) }))
        }
    }

    /// The newest entry of the same work, if that failed the same way a short while ago.
    private func sameFailure(
        as waiting: WaitingEvent, of work: WorkState, in batch: EventBatch, _ store: any EventLogStore
    ) async throws -> EventBatch.Earlier? {
        guard work.state == .failed, let cause = waiting.event.repeatedCause else { return nil }
        let kind = waiting.event.kind
        var newest = batch.newest(kind)
        if newest == nil {
            let query = EventQuery(categories: Set(EventCategory(rawValue: kind.category).map { [$0] } ?? []))
            let own = batch.savedID(of: work.work)
            newest = try await store.rows(matching: query, before: nil, limit: 20)
                .first { $0.event.kind == kind.rawValue && $0.id != own }
                .map { EventBatch.Earlier(id: $0.id, event: $0.event) }
        }
        guard let newest, newest.event.state == .failed,
              (0...limits.repeatWithin).contains(waiting.time - newest.event.lastAt),
              case .known(let event, _) = EventLogEntry.Contents(kind: kind.rawValue, json: newest.event.contents),
              event.repeatedCause == cause
        else { return nil }
        return newest
    }

    private func currentRun(in store: any EventLogStore) async throws -> Int64 {
        if let run { return run }
        let newest = try await store.rows(matching: EventQuery(), before: nil, limit: 1).first
        // Nothing else asks for it meanwhile: only one batch is saved at a time.
        let next = (newest?.event.run ?? 0) + 1
        // Whatever still says that it runs: chidori ended before it was done.
        if try await store.interruptRunning(before: next) > 0 { tell(.removed) }
        run = next
        return next
    }

    /// The newest start before this run, if the log still has it. `lastHeardOf` is nil if chidori was
    /// quit after it.
    private func lastStart(
        before run: Int64, in store: any EventLogStore
    ) async throws -> (version: String?, lastHeardOf: Int64?)? {
        let newest = try await store.rows(matching: EventQuery(), before: nil, limit: 20)
        guard let lastRun = newest.first?.event.run, lastRun < run else { return nil }
        // Not only of the newest one: an entry before it can have grown later.
        let lastHeardOf = newest.lazy.filter { $0.event.run == lastRun }.map(\.event.lastAt).max()
        var wasQuit = false
        var last: Int64?
        while true {
            let rows = try await store.rows(matching: EventQuery(categories: [.chidori]), before: last, limit: 50)
            for row in rows {
                switch EventLogEntry(row).event {
                case .quit: wasQuit = true
                case .opened(let start): return (start.version, wasQuit ? nil : lastHeardOf)
                default: break
                }
            }
            guard let oldest = rows.last else { return nil }
            last = oldest.id
        }
    }

    // MARK: - Cleaning up

    private func cleanUp() async {
        do {
            let (time, limits) = (clock.nowMilliseconds() - limits.age, limits)
            let left = try await withStore {
                try await $0.cleanUp(lastBefore: time, limit: limits.entries, target: limits.entriesAfterCleanUp)
            }
            // Nobody knows before the first time.
            if entryCount.map({ left < $0 }) ?? true { tell(.removed) }
            entryCount = left
        } catch {
            failed(error)
        }
        if dailyCleanUp == nil {
            // `weak`, so that this loop doesn't keep the log for good.
            dailyCleanUp = Task { [weak self, pauseBetweenCleanUps] in
                while (try? await pauseBetweenCleanUps()) != nil, let self {
                    await self.cleanUp()
                }
            }
        }
    }

    // MARK: - The file

    /// Runs `body`. If it finds that the file is damaged, replaces it and runs it once more.
    private func withStore<Result: Sendable>(
        _ body: (any EventLogStore) async throws -> Result
    ) async throws -> Result {
        let file = damagedFiles
        do {
            return try await body(try await openedStore())
        } catch EventLogStoreError.damaged {
            // Someone else can have found the same damage, and replaced the file already.
            if file == damagedFiles {
                guard damagedFiles == 0 else { throw EventLogStoreError.damaged }
                damagedFiles += 1
                // SQLite finds the files beside its own by name, so the old one could still change
                // those of the new one if it were open.
                opening = Task { [openStore, old = opening] in
                    await (try? old?.value)?.close()
                    return try await openStore(true)
                }
                lostEarlierEntries = true
                growing = GrowingEntries()
                works = [:]
                tell(.removed)
            }
            return try await body(try await openedStore())
        }
    }

    /// All who need the file wait for the same task, so it is never opened twice.
    private func openedStore() async throws -> any EventLogStore {
        let task = opening ?? Task { [openStore, isReplacing = damagedFiles > 0] in try await openStore(isReplacing) }
        opening = task
        do {
            return try await task.value
        } catch {
            // The next batch tries again.
            if opening == task { opening = nil }
            throw error
        }
    }
}
