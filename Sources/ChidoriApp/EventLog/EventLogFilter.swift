import Foundation
import ChidoriDomain
import ChidoriServices

/// Which entries the window shows. All of it applies together.
struct EventLogFilter: Equatable, Sendable {
    enum Level: CaseIterable, Sendable {
        case everything, warnings, errors
    }

    enum When: CaseIterable, Sendable {
        case anyTime, today, last7Days, last30Days
        /// From `firstDay` to `lastDay`, both included.
        case dates
    }

    /// Any part of what the window shows of an entry, the whole path of its folder and its date included.
    var search = ""
    /// Any of them, or all if it is empty.
    var categories: Set<EventCategory> = []
    var level = Level.everything
    var when = When.anyTime
    /// Any moment of that day.
    var firstDay: Date
    var lastDay: Date
    /// Only this folder and those inside it.
    var folder: RelativePath?

    /// - Parameter now: The days for `dates` begin with today.
    init(now: Date = .now) { (firstDay, lastDay) = (now, now) }

    private var searchedText: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isActive: Bool {
        !searchedText.isEmpty || !categories.isEmpty || level != .everything || when != .anyTime || folder != nil
    }

    /// The part that the file of the log can answer.
    ///
    /// - Parameter calendar: It knows where a day begins and ends in the Mac's time zone, also on a day
    ///   that has 23 or 25 hours because the clocks change.
    func query(now: Date, calendar: Calendar) -> EventQuery {
        var query = EventQuery(categories: categories)
        query.leastSeverity = switch level {
        case .everything: .routine
        case .warnings: .warning
        case .errors: .error
        }
        func start(daysAgo: Int) -> Int64? {
            calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)).map(Self.milliseconds)
        }
        switch when {
        case .anyTime: break
        case .today: query.from = start(daysAgo: 0)
        // Today is one of them.
        case .last7Days: query.from = start(daysAgo: 6)
        case .last30Days: query.from = start(daysAgo: 29)
        case .dates:
            let (first, last) = (min(firstDay, lastDay), max(firstDay, lastDay))
            query.from = Self.milliseconds(calendar.startOfDay(for: first))
            query.until = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)).map(Self.milliseconds)
        }
        return query
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

    /// The rest, which needs the text of an entry. Made once for all entries, because folding the
    /// searched text takes longer than comparing it.
    var match: Match { Match(text: CanonicalText.folded(searchedText), folder: folder) }

    struct Match: Sendable {
        fileprivate let text: String
        fileprivate let folder: RelativePath?

        /// Names are compared as elsewhere in chidori: neither case nor how accents are stored matter.
        func fits(_ event: ShownEvent) -> Bool {
            if let folder {
                guard let path = event.folder.flatMap({ try? RelativePath($0.path) }),
                      path.canonicalKey == folder.canonicalKey || path.isInside(folder) else { return false }
            }
            return text.isEmpty || CanonicalText.folded(event.searchedText).contains(text)
        }
    }
}
