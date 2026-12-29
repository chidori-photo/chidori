/// What an entry is about. Its raw value is what comes before the dot in the kind of an event.
public enum EventCategory: String, CaseIterable, Sendable {
    case changes
    case chidori
}

/// How much an entry matters. The numbers are in the file.
///
/// A struct with constants and not an enum, because a newer version can have written a number that
/// this one doesn't know. It is kept as it is, and a higher one always matters more.
public struct EventSeverity: RawRepresentable, Hashable, Comparable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let routine = EventSeverity(rawValue: 0)
    public static let warning = EventSeverity(rawValue: 1)
    public static let error = EventSeverity(rawValue: 2)

    public static func < (lhs: EventSeverity, rhs: EventSeverity) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// How far the work is that an entry is about. What takes no time is done from the start.
///
/// Like `EventSeverity`, it also holds one that only a newer version knows.
public struct EventState: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let running = EventState(rawValue: "running")
    public static let done = EventState(rawValue: "done")
    public static let stopped = EventState(rawValue: "stopped")
    public static let failed = EventState(rawValue: "failed")
    /// chidori ended before the work did.
    public static let interrupted = EventState(rawValue: "interrupted")
}

/// Which entries are wanted, as far as the file can tell. All conditions apply together.
public struct EventQuery: Equatable, Sendable {
    /// Any of them, or all if it is empty.
    public var categories: Set<EventCategory>
    /// `routine` leaves out nothing, not even a lower one of a newer version.
    public var leastSeverity: EventSeverity
    /// Only entries that were still true at this time or later. What is running still is.
    public var from: Int64?
    /// Only entries that began before this time.
    public var until: Int64?

    public init(
        categories: Set<EventCategory> = [], leastSeverity: EventSeverity = .routine,
        from: Int64? = nil, until: Int64? = nil
    ) {
        self.categories = categories
        self.leastSeverity = leastSeverity
        self.from = from
        self.until = until
    }
}

/// An entry of the event log, for reading.
public struct EventLogEntry: Equatable, Identifiable, Sendable {
    /// What happened.
    public enum Contents: Equatable, Sendable {
        /// `others` are details that a newer version wrote, by their names.
        case known(LoggedEvent, others: [String: String])
        /// Of a newer version, or damaged: the kind and the JSON as they are.
        case unknown(kind: String, json: String)
    }

    public let id: Int64
    public let startedAt: Int64
    public let endedAt: Int64?
    public let lastAt: Int64
    public let state: EventState
    public let severity: EventSeverity
    public let count: Int
    public let contents: Contents

    public init(_ row: EventLogRow) {
        id = row.id
        startedAt = row.event.startedAt
        endedAt = row.event.endedAt
        lastAt = row.event.lastAt
        state = row.event.state
        severity = row.event.severity
        count = row.event.count
        contents = Contents(kind: row.event.kind, json: row.event.contents)
    }

    /// Nil if only a newer version knows the event.
    public var event: LoggedEvent? {
        if case .known(let event, _) = contents { event } else { nil }
    }
}
