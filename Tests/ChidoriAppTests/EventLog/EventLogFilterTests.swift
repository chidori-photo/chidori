// Covers features/app/find-in-event-log.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Berlin, where the clocks go forward on March 29, 2026 and back on October 25.
private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    return calendar
}()

/// A time there, such as "2026-03-28 23:30".
private func time(_ text: String) throws -> Date {
    let parts = text.split { "- :".contains($0) }.compactMap { Int($0) }
    return try #require(berlin.date(from: DateComponents(
        year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])))
}

private func milliseconds(_ text: String) throws -> Int64 { Int64(try time(text).timeIntervalSince1970 * 1_000) }

private let harbor = LoggedFolder(path: "Library/Harbor", id: 7)
private let texts = EventLogText(labels: .colors)

private func entry(
    _ event: LoggedEvent, _ start: Int64 = 0, to last: Int64? = nil, _ severity: EventSeverity? = nil,
    _ state: EventState = .done
) throws -> EventLogEntry {
    EventLogEntry(id: 1, event, startedAt: start, lastAt: last ?? start, state: state, severity: severity)
}

private func labels(in folder: LoggedFolder?) -> LoggedEvent {
    .labels(ChangedPhotos(
        action: LoggedAction(.setLabel(.red)), photoCount: 240, folder: folder, firstChange: 1, lastChange: 1))
}

private func fits(_ filter: EventLogFilter, _ entry: EventLogEntry, now: Date = .now) -> Bool {
    filter.query(now: now, calendar: berlin).fits(entry) && filter.match.fits(ShownEvent(entry, texts: texts))
}

private func filter(_ change: (inout EventLogFilter) throws -> Void) rethrows -> EventLogFilter {
    var filter = EventLogFilter()
    try change(&filter)
    return filter
}

@Suite struct EventLogFilterTests {
    @Test func withoutAFilterEverythingFits() throws {
        #expect(!EventLogFilter().isActive)
        #expect(fits(EventLogFilter(), try entry(.quit)))
        #expect(!filter { $0.search = "  " }.isActive, "only spaces")
    }

    /// Whatever can be read in the row, wherever it is.
    @Test(arguments: [
        ("harb", true), ("HARBOR", true), ("red label", true), ("240 photos", true), ("my changes", true),
        ("2001", true), ("september", true), ("library/HAR", true), (" Harbor ", true), ("Meadow", false), ("Warning", false),
    ])
    func theSearchFindsAnyPartOfWhatIsShown(text: String, isFound: Bool) throws {
        let september2001: Int64 = 1_000_000_000_000
        #expect(fits(filter { $0.search = text }, try entry(labels(in: harbor), september2001)) == isFound)
        #expect(filter { $0.search = text }.isActive)
    }

    /// As for keywords and folders: how an accent is stored doesn't matter, but the accent does.
    @Test func theSearchComparesNamesAsElsewhere() throws {
        let cafe = try entry(labels(in: LoggedFolder(path: "Library/Cafe\u{301}", id: 1)))
        #expect(fits(filter { $0.search = "CAF\u{c9}" }, cafe))
        #expect(!fits(filter { $0.search = "cafe" }, cafe))
    }

    @Test func aCategoryOrMoreCanBeChosen() throws {
        let (change, quit) = (try entry(labels(in: harbor)), try entry(.quit))
        let mine = filter { $0.categories = [.changes] }
        #expect(mine.isActive && fits(mine, change) && !fits(mine, quit))
        let both = filter { $0.categories = [.changes, .chidori] }
        #expect(fits(both, change) && fits(both, quit))
    }

    @Test func aLevelLeavesOutWhatMattersLess() throws {
        // The first and the last are of a newer version.
        let entries = try (-1...3).map { try entry(.quit, 0, EventSeverity(rawValue: $0)) }
        func levels(_ level: EventLogFilter.Level) -> [Bool] { entries.map { fits(filter { $0.level = level }, $0) } }
        #expect(levels(.everything) == [true, true, true, true, true])
        #expect(levels(.warnings) == [false, false, true, true, true])
        #expect(levels(.errors) == [false, false, false, true, true])
    }

    @Test func aFolderIsShownWithThoseInsideIt() throws {
        let filter = filter { $0.folder = try? RelativePath("library/harbor") }
        #expect(filter.isActive)
        #expect(fits(filter, try entry(labels(in: harbor))))
        #expect(fits(filter, try entry(labels(in: LoggedFolder(path: "Library/Harbor/Boats", id: 8)))))
        for other in ["Library/Harbors", "Library", "Library/Lake/Harbor"] {
            #expect(!fits(filter, try entry(labels(in: LoggedFolder(path: other, id: 9)))))
        }
        #expect(!fits(filter, try entry(.quit)), "it has no folder")
    }

    // MARK: - Time

    /// On Sunday, at noon. That day the clocks went forward, so seven days are an hour shorter.
    @Test(arguments: [
        (.today, "2026-03-29 00:00"), (.last7Days, "2026-03-23 00:00"), (.last30Days, "2026-02-28 00:00"),
    ] as [(EventLogFilter.When, String)])
    func recentDaysBeginAtMidnight(when: EventLogFilter.When, first: String) throws {
        let query = filter { $0.when = when }.query(now: try time("2026-03-29 12:00"), calendar: berlin)
        #expect(query.from == (try milliseconds(first)))
        #expect(query.until == nil)
    }

    /// Both days belong to it, the one with 23 hours and the one with 25.
    @Test(arguments: [("2026-03-29", "2026-03-30", 23), ("2026-10-25", "2026-10-26", 25)])
    func aRangeOfDaysIsRightWhenTheClocksChange(day: String, next: String, hours: Int64) throws {
        let query = try filter {
            $0.when = .dates
            ($0.firstDay, $0.lastDay) = (try time("\(day) 15:00"), try time("\(day) 01:00"))
        }.query(now: .now, calendar: berlin)
        #expect(query.from == (try milliseconds("\(day) 00:00")))
        #expect(query.until == (try milliseconds("\(next) 00:00")))
        #expect(try #require(query.until) - #require(query.from) == hours * 60 * 60 * 1_000)
    }

    /// The user can choose the last day first.
    @Test func theOrderOfTheTwoDaysDoesNotMatter() throws {
        func query(_ first: String, _ last: String) throws -> EventQuery {
            try filter {
                $0.when = .dates
                ($0.firstDay, $0.lastDay) = (try time(first), try time(last))
            }.query(now: .now, calendar: berlin)
        }
        #expect(try query("2026-12-01 10:00", "2026-12-03 09:00") == query("2026-12-03 23:00", "2026-12-01 00:00"))
        #expect(try query("2026-12-01 10:00", "2026-12-03 09:00").until == milliseconds("2026-12-04 00:00"))
    }

    @Test func whatLastsOverMidnightIsFoundOnBothDays() throws {
        let night = try entry(.quit, milliseconds("2026-12-01 23:50"), to: milliseconds("2026-12-02 00:10"))
        func isFound(_ day: String) throws -> Bool {
            fits(try filter {
                $0.when = .dates
                ($0.firstDay, $0.lastDay) = (try time("\(day) 12:00"), try time("\(day) 12:00"))
            }, night)
        }
        #expect(try ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03"].map(isFound) == [false, true, true, false])
        let running = try entry(.quit, milliseconds("2026-12-01 23:50"), nil, .running)
        #expect(fits(filter { $0.when = .today }, running, now: try time("2026-12-05 12:00")))
    }

    @Test func everythingAppliesTogether() throws {
        let start = try milliseconds("2026-12-01 12:00")
        let all = try filter {
            $0.search = "red"
            $0.categories = [.changes]
            $0.level = .warnings
            $0.when = .dates
            ($0.firstDay, $0.lastDay) = (try time("2026-12-01 00:00"), try time("2026-12-01 00:00"))
            $0.folder = try RelativePath("Library")
        }
        #expect(fits(all, try entry(labels(in: harbor), start, .warning)))
        // One of them doesn't fit each time.
        #expect(!fits(all, try entry(.ratings(ChangedPhotos(
            action: nil, photoCount: 1, folder: harbor, firstChange: 1, lastChange: 1)), start, .warning)))
        #expect(!fits(all, try entry(labels(in: harbor), start, .routine)))
        #expect(!fits(all, try entry(labels(in: harbor), start + 24 * 60 * 60 * 1_000, .warning)))
        #expect(!fits(all, try entry(labels(in: LoggedFolder(path: "Other", id: 1)), start, .warning)))
        #expect(!fits(all, try entry(.quit, start, .warning)))
    }
}

extension EventLogEntry {
    /// As the log makes them.
    init(
        id: Int64, _ event: LoggedEvent, startedAt: Int64 = 0, lastAt: Int64? = nil, state: EventState = .done,
        severity: EventSeverity? = nil, others: [String: String] = [:]
    ) {
        self.init(
            id: id, startedAt: startedAt, endedAt: lastAt ?? startedAt, lastAt: lastAt ?? startedAt, state: state,
            severity: severity ?? event.severity, count: 1, contents: .known(event, others: others))
    }
}
