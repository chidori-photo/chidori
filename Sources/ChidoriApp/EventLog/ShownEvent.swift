import Foundation
import ChidoriServices

/// An entry of the event log as the window shows it.
struct ShownEvent: Equatable, Identifiable, Sendable {
    let id: Int64
    let severity: EventSeverity
    /// Nil if only a newer version knows it.
    let category: EventCategory?
    let folder: LoggedFolder?
    let startedAt: Date
    /// Nil if it goes on, or if nobody knows when it ended.
    let endedAt: Date?
    /// Only the time of day. The heading above has the day.
    let time: String
    let kind: String
    let text: String
    /// What the user can do about a warning or an error, if there is something.
    let advice: String?

    init(_ entry: EventLogEntry, texts: EventLogText) {
        id = entry.id
        severity = entry.severity
        folder = entry.event?.folder
        // Of a newer version, the kind can still be in a category that this one knows.
        category = EventCategory(rawValue: entry.categoryName)
        startedAt = EventLogText.date(entry.startedAt)
        endedAt = entry.endedAt.map(EventLogText.date)
        time = startedAt.formatted(date: .omitted, time: .shortened)
        kind = category.map(EventLogText.name(of:)) ?? entry.categoryName
        text = texts.text(for: entry)
        advice = EventLogText.advice(for: entry)
    }

    /// Everything that can be read about it, with its day in the words of the heading and as it is copied.
    /// Made only while something is searched for, because dates take a while.
    var searchedText: String {
        [
            EventLogText.time(startedAt), startedAt.formatted(date: .complete, time: .omitted), kind,
            EventLogText.name(of: severity) ?? "", text, folder?.path ?? "",
        ].joined(separator: " ")
    }

    /// One line, whose parts go into columns of their own in a table.
    var copiedText: String {
        [EventLogText.time(startedAt), kind, EventLogText.name(of: severity) ?? "", text, folder?.path ?? ""]
            .joined(separator: "\t")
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
