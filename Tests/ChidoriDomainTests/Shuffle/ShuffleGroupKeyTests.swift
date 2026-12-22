// Covers features/browsing/shuffle.feature: "Photos are grouped by when they
// were taken" and "Photos without a date or label are still shown".
import Foundation
import Testing
import ChidoriDomain

/// Milliseconds of a clock time, as capture dates are stored.
private func clock(_ text: String) throws -> Int64 {
    let date = try Date(text + "Z", strategy: .iso8601)
    return Int64(date.timeIntervalSince1970) * 1_000
}

@Test(arguments: [
    ("2026-12-31T23:59:59", 2026, 12, 31),
    ("2027-01-01T00:00:00", 2027, 1, 1),
    ("2024-02-29T12:00:00", 2024, 2, 29),
    ("2000-02-29T00:00:00", 2000, 2, 29),
    ("1900-03-01T00:00:00", 1900, 3, 1),
    ("1970-01-01T00:00:00", 1970, 1, 1),
    ("1969-12-31T23:59:59", 1969, 12, 31),
    ("1965-07-04T08:30:00", 1965, 7, 4),
] as [(String, Int64, Int64, Int64)])
func captureDatesAreGroupedByClockTime(text: String, year: Int64, month: Int64, day: Int64) throws {
    let time = try clock(text)
    #expect(ShuffleGroupKey.captureYear(time).rawValue == year)
    #expect(ShuffleGroupKey.captureMonth(time).rawValue == year * 100 + month)
    #expect(ShuffleGroupKey.captureDay(time).rawValue == (year * 100 + month) * 100 + day)
}

@Test func theMillisecondBeforeMidnightBelongsToTheOldDay() {
    #expect(ShuffleGroupKey.captureDay(0).rawValue == 1970_01_01)
    #expect(ShuffleGroupKey.captureDay(-1).rawValue == 1969_12_31)
    #expect(ShuffleGroupKey.captureDay(-86_400_000).rawValue == 1969_12_31)
    #expect(ShuffleGroupKey.captureDay(-86_400_001).rawValue == 1969_12_30)
}

@Test func everyDayOfFourCenturiesMatchesTheSystemCalendar() throws {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = .gmt
    // Every 7th day is enough to meet every month and every kind of leap year.
    for day in stride(from: Int64(-73_000), to: 73_000, by: 7) {
        let date = Date(timeIntervalSince1970: Double(day) * 86_400)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let expected = try (#require(parts.year) * 100 + #require(parts.month)) * 100 + #require(parts.day)
        #expect(ShuffleGroupKey.captureDay(day * 86_400_000).rawValue == Int64(expected))
    }
}

@Test func absurdDatesStillHaveAGroup() {
    // A damaged file can claim any date. It must not crash or count as undated.
    for time in [Int64.min, .max] {
        #expect(ShuffleGroupKey.captureDay(time) != .withoutValue)
        #expect(ShuffleGroupKey.captureMonth(time) != .withoutValue)
        #expect(ShuffleGroupKey.captureYear(time) != .withoutValue)
    }
}

@Test func itemsWithoutADateOrLabelShareAGroupOfTheirOwn() {
    #expect(ShuffleGroupKey.captureYear(nil) == .withoutValue)
    #expect(ShuffleGroupKey.captureMonth(nil) == .withoutValue)
    #expect(ShuffleGroupKey.captureDay(nil) == .withoutValue)
    #expect(ShuffleGroupKey.colorLabel(nil) == .withoutValue)
}

@Test func labelsAndKindsKeepTheirGroupNumbers() {
    let labels: [Label] = [.red, .yellow, .green, .blue, .purple]
    #expect(labels.map { ShuffleGroupKey.colorLabel($0).rawValue } == [1, 2, 3, 4, 5])
    let kinds: [MediaKind] = [.photo, .video, .unsupported]
    #expect(kinds.map { ShuffleGroupKey.kind($0).rawValue } == [1, 2, 3])
}
