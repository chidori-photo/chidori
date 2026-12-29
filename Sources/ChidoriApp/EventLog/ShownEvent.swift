import ChidoriServices

/// An entry of the event log as the window shows it.
struct ShownEvent: Equatable, Identifiable, Sendable {
    let id: Int64
    let severity: EventSeverity
    /// Nil if only a newer version knows it.
    let category: EventCategory?
    let folder: LoggedFolder?
    let time: String
    let kind: String
    let text: String

    init(_ entry: EventLogEntry, texts: EventLogText) {
        id = entry.id
        severity = entry.severity
        folder = entry.event?.folder
        // Of a newer version, the kind can still be in a category that this one knows.
        category = EventCategory(rawValue: entry.categoryName)
        time = EventLogText.time(entry.startedAt)
        kind = category.map(EventLogText.name(of:)) ?? entry.categoryName
        text = texts.text(for: entry)
    }

    /// Everything that can be read in the row.
    var searchedText: String { "\(time) \(kind) \(EventLogText.name(of: severity) ?? "") \(text)" }

    /// One line, whose parts go into columns of their own in a table.
    var copiedText: String {
        [time, kind, EventLogText.name(of: severity) ?? "", text].joined(separator: "\t")
    }
}

/// The entries that were found, the newest first.
///
/// The search goes from the newest to the oldest entry in parts, and meanwhile new entries come.
/// This puts both together, whichever is first. It knows nothing of the log or the window.
struct FoundEvents: Equatable, Sendable {
    private(set) var events: [ShownEvent] = []
    /// Whether the search has come to the oldest entry.
    private(set) var isComplete = false
    /// The search has seen this entry and all newer ones.
    private var searchedDownTo = Int64.max
    /// News of entries that it hasn't come to. It can still find what they were before.
    private var waiting: [Int64: ShownEvent?] = [:]

    /// The next part of the search.
    ///
    /// - Parameter id: The oldest entry that it looked at, or nil at the end.
    mutating func add(_ found: [ShownEvent], downTo id: Int64?) {
        events += found
        searchedDownTo = id ?? .min
        isComplete = id == nil
        for (id, event) in waiting where id >= searchedDownTo {
            place(event, id)
            waiting[id] = nil
        }
    }

    /// An entry is new or has grown.
    ///
    /// - Parameter event: Nil if it doesn't fit the filter.
    mutating func hear(_ event: ShownEvent?, id: Int64) {
        if id >= searchedDownTo { place(event, id) } else { waiting.updateValue(event, forKey: id) }
    }

    private mutating func place(_ event: ShownEvent?, _ id: Int64) {
        let place = Self.place(of: id, in: events)
        if place < events.count, events[place].id == id { events.remove(at: place) }
        if let event { events.insert(event, at: place) }
    }

    /// Where an entry is, or where it belongs: IDs go down, so this halves the list again and again.
    static func place(of id: Int64, in events: [ShownEvent]) -> Int {
        var range = 0..<events.count
        while !range.isEmpty {
            let middle = range.lowerBound + range.count / 2
            range = events[middle].id > id ? middle + 1..<range.upperBound : range.lowerBound..<middle
        }
        return range.lowerBound
    }
}
