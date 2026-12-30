// Covers "A heading for each day" in features/app/find-in-event-log.feature.
import Foundation
import Testing
import ChidoriServices
@testable import ChidoriApp

/// Berlin, where March 29, 2026 has 23 hours and October 25 has 25.
private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    return calendar
}()

private func shown(_ id: Int64, at time: Date) -> ShownEvent {
    ShownEvent(
        EventLogEntry(id: id, .quit, startedAt: Int64(time.timeIntervalSince1970 * 1_000)),
        texts: EventLogText(labels: .colors))
}

private extension DayRows {
    /// The IDs of the entries, and nil for each heading.
    var ids: [Int64?] { (0..<count).map { event(at: $0)?.id } }
    /// The day of each heading in the month.
    var days: [Int] { (0..<count).compactMap { day(at: $0) }.map { berlin.component(.day, from: $0) } }
}

@Suite struct DayRowsTests {
    private func time(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(berlin.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
    }

    @Test func eachDayBeginsWithAHeading() throws {
        let rows = DayRows([
            shown(5, at: try time(12, 29, 0)), shown(4, at: try time(12, 28, 23, 59)), shown(3, at: try time(12, 28, 0)),
            shown(2, at: try time(12, 26, 12)),
        ], calendar: berlin)
        #expect(rows.ids == [nil, 5, nil, 4, 3, nil, 2])
        #expect(rows.days == [29, 28, 26])
        #expect(rows.day(at: 1) == nil)
        #expect(rows.event(at: 7) == nil && rows.event(at: -1) == nil && rows.day(at: 7) == nil)
    }

    @Test func withoutEntriesThereIsNothing() {
        #expect(DayRows([], calendar: berlin).count == 0)
        #expect(DayRows([], calendar: berlin).row(ofOrAfter: 1) == nil)
        #expect(DayRows([], calendar: berlin).event(at: 0) == nil)
    }

    @Test(arguments: [(3, 29), (10, 25)])
    func aDayOnWhichTheClocksChangeIsOneDay(month: Int, day: Int) throws {
        let rows = DayRows([
            shown(4, at: try time(month, day + 1, 0)), shown(3, at: try time(month, day, 23, 30)),
            shown(2, at: try time(month, day, 0)), shown(1, at: try time(month, day - 1, 23, 30)),
        ], calendar: berlin)
        #expect(rows.ids == [nil, 4, nil, 3, 2, nil, 1])
    }

    /// The order is that of the entries. So a day can come twice if the clock was set back.
    @Test func aClockThatWasSetBackGivesADayTwoHeadings() throws {
        let rows = DayRows([
            shown(3, at: try time(12, 28, 9)), shown(2, at: try time(12, 29, 9)), shown(1, at: try time(12, 28, 8)),
        ], calendar: berlin)
        #expect(rows.ids == [nil, 3, nil, 2, nil, 1])
        #expect(rows.days == [28, 29, 28])
    }

    @Test func anEntryIsFoundByItsIDOrTheNextOlderOne() throws {
        // Only even IDs, three for each day.
        let first = try time(6, 25, 12)
        let events = (0..<60).map { (index: Int) -> ShownEvent in
            let daysBefore = Double(index / 3)
            return shown(Int64(120 - 2 * index), at: first.addingTimeInterval(-daysBefore * 86_400))
        }
        let rows = DayRows(events, calendar: berlin)
        #expect(rows.count == 80)
        for row in 0..<rows.count {
            let isHeading = row % 4 == 0
            #expect((rows.day(at: row) != nil) == isHeading)
            #expect((rows.event(at: row) == nil) == isHeading)
            guard let id = rows.event(at: row)?.id else { continue }
            #expect(rows.row(of: id) == row)
            #expect(rows.row(ofOrAfter: id) == row)
            #expect(rows.row(of: id + 1) == nil)
            #expect(rows.row(ofOrAfter: id + 1) == row)
        }
        #expect(rows.row(ofOrAfter: 1) == 79, "all older ones are gone")
    }
}
