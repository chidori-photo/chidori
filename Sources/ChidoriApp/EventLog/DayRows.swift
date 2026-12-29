import Foundation

/// The rows of the event log's table: the entries, and a heading before the first one of each day.
///
/// The log knows nothing of days, because where one begins depends on the Mac's time zone. The clock can
/// be set back, so the same day can come twice.
struct DayRows {
    private struct Heading {
        /// When the day begins.
        let day: Date
        /// Where its first entry is among `events`.
        let firstEvent: Int
    }

    let events: [ShownEvent]
    private let headings: [Heading]

    init(_ events: [ShownEvent] = [], calendar: Calendar = .autoupdatingCurrent) {
        self.events = events
        var headings: [Heading] = []
        // Asking the calendar takes much longer than comparing, so it is asked once for each day.
        var day = Date.distantPast..<Date.distantPast
        for index in events.indices where !day.contains(events[index].startedAt) {
            // Not 24 hours, because the clocks can change on that day.
            guard let found = calendar.dateInterval(of: .day, for: events[index].startedAt) else { continue }
            day = found.start..<found.end
            headings.append(Heading(day: found.start, firstEvent: index))
        }
        self.headings = headings
    }

    var count: Int { events.count + headings.count }

    /// The day that a row is the heading of, or nil if it has an entry.
    func day(at row: Int) -> Date? {
        let before = headingCount { headings[$0].firstEvent + $0 <= row }
        return before > 0 && headings[before - 1].firstEvent + before - 1 == row ? headings[before - 1].day : nil
    }

    /// Nil for a heading, and for a row that isn't there.
    func event(at row: Int) -> ShownEvent? {
        let before = headingCount { headings[$0].firstEvent + $0 <= row }
        guard before == 0 || headings[before - 1].firstEvent + before - 1 != row,
              events.indices.contains(row - before) else { return nil }
        return events[row - before]
    }

    /// Nil if the entry isn't there.
    func row(of id: Int64) -> Int? {
        let index = FoundEvents.place(of: id, in: events)
        return index < events.count && events[index].id == id ? row(ofEventAt: index) : nil
    }

    /// The row of an entry, or of the next older one if it is gone. Nil without any entries.
    func row(ofOrAfter id: Int64) -> Int? {
        events.isEmpty ? nil : row(ofEventAt: min(FoundEvents.place(of: id, in: events), events.count - 1))
    }

    private func row(ofEventAt index: Int) -> Int { index + headingCount { headings[$0].firstEvent <= index } }

    /// How many headings from the first one on fit. Halves them again and again, as `FoundEvents` does.
    private func headingCount(while fits: (Int) -> Bool) -> Int {
        var range = 0..<headings.count
        while !range.isEmpty {
            let middle = range.lowerBound + range.count / 2
            range = fits(middle) ? middle + 1..<range.upperBound : range.lowerBound..<middle
        }
        return range.lowerBound
    }
}
