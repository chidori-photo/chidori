/// Why the file of the event log can't be used.
public enum EventLogStoreError: Error, Equatable, Sendable {
    /// SQLite can't read the file, so only a new one helps.
    case damaged
    /// Anything else, such as a full disk or a locked file, with the code of SQLite or macOS.
    /// Never a path or a part of an entry, because it goes to the log of macOS.
    case failed(code: String)
}

/// The part of an entry that never changes (decision 0030, section 3).
///
/// `kind` and `contents` are plain texts here, so that the file knows nothing of the events. One that
/// this version doesn't know is kept as it is, and so are a state and a severity.
public struct StoredEvent: Equatable, Sendable {
    /// Milliseconds since the Unix epoch, as all times here.
    public var startedAt: Int64
    /// Nil while the work goes on.
    public var endedAt: Int64?
    /// When the entry was last true. Never before `startedAt`, unless the clock was set back.
    public var lastAt: Int64
    public var state: EventState
    public var severity: EventSeverity
    /// How often the same happened.
    public var count: Int
    /// Which run of chidori it was, counted up from 1.
    public var run: Int64
    /// Such as `changes.labels`. What comes before the dot is the category.
    public var kind: String
    /// JSON, always an object.
    public var contents: String

    public init(
        startedAt: Int64, endedAt: Int64?, lastAt: Int64, state: EventState = .done,
        severity: EventSeverity = .routine, count: Int = 1, run: Int64, kind: String, contents: String
    ) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastAt = lastAt
        self.state = state
        self.severity = severity
        self.count = count
        self.run = run
        self.kind = kind
        self.contents = contents
    }
}

/// An entry as it is in the file.
public struct EventLogRow: Equatable, Sendable {
    /// A higher one is newer, whatever the clock said. None is ever used again in the same file.
    public let id: Int64
    public let event: StoredEvent

    public init(id: Int64, event: StoredEvent) {
        self.id = id
        self.event = event
    }
}

/// A new entry, or a new version of one that is there.
public struct EventToSave: Equatable, Sendable {
    /// Nil for a new one.
    public let id: Int64?
    public let event: StoredEvent

    public init(id: Int64? = nil, _ event: StoredEvent) {
        self.id = id
        self.event = event
    }
}

/// The file of the event log. Only `EventLog` uses it.
///
/// The functions are `async` and must not hold up a thread, so that a disk that hangs costs none.
/// They throw nothing but `EventLogStoreError` and `CancellationError`.
public protocol EventLogStore: Sendable {
    /// Saves all of `events` and takes out the entries with `removing`, or does neither. Returns the
    /// IDs of `events` in the same order. New ones get IDs that go up. A new version of an entry that
    /// is gone is left out, and so is an ID to remove that no entry has.
    func save(_ events: [EventToSave], removing: [Int64]) async throws -> [Int64]

    /// The newest entry of this kind, or nil if there is none, however many entries came after it.
    ///
    /// - Parameter id: The entry to leave out.
    func newest(kind: String, besides id: Int64?) async throws -> EventLogRow?

    /// The newest entries that fit, the newest first, at most `limit`.
    ///
    /// - Parameter id: Only entries with a lower one, to go on after the last entry of the call before.
    func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow]

    /// How many entries there are, and the ID of the newest one, or nil if there is none.
    func count() async throws -> (entries: Int, newestID: Int64?)

    /// Removes the entries whose last time is before `time`. If there are more than `limit` then,
    /// it removes more until `target` are left: the least severe first, and of those the oldest.
    ///
    /// - Returns: How many are left.
    func cleanUp(lastBefore time: Int64, limit: Int, target: Int) async throws -> Int

    /// Marks every entry that still says that its work runs, and that a run before `run` wrote, as
    /// interrupted: chidori ended before the work did.
    ///
    /// - Returns: How many it marked.
    func interruptRunning(before run: Int64) async throws -> Int

    /// Lets go of the file, before a new one takes its place. Every later call fails.
    func close() async
}

extension EventLogStore {
    /// Saves all of them or none.
    public func save(_ events: [EventToSave]) async throws -> [Int64] {
        try await save(events, removing: [])
    }
}
