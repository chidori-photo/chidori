// Covers "Several backups on one day" in features/catalog/catalog-backup.feature.
import Foundation
import Testing
@testable import ChidoriDomain

/// Five hours behind UTC in winter, and four in summer. There, a day of UTC begins in the evening.
private let newYork: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
    return calendar
}()

/// A time in New York, in March 2027.
private func march(_ day: Int, _ hour: Int) throws -> Date {
    try #require(newYork.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour)))
}

/// Makes these backups one after the other, and returns those that are left after each.
private func keep(_ backups: [CatalogBackupName]) -> [[CatalogBackupName]] {
    var kept: [CatalogBackupName] = []
    return backups.map { new in
        let removed = CatalogBackupName.outdated(among: kept, after: new, in: newYork)
        #expect(!removed.contains(new))
        kept = (kept + [new]).filter { !removed.contains($0) }
        return kept
    }
}

@Test func severalBackupsOnOneDayDoNotPushOutThoseOfEarlierDays() throws {
    let earlier = try (1...4).map { CatalogBackupName(time: try march($0, 9), catalogNumber: 1, annotationCount: 100) }
    let busyDay = try (8...23).map { CatalogBackupName(time: try march(5, $0), catalogNumber: 1, annotationCount: 100) }
    for (count, kept) in keep(earlier + busyDay).dropFirst(4).enumerated() {
        #expect(Set(kept) == Set(earlier + busyDay[...count]))
    }
    // Of a day that is over, only the last one is left.
    let next = CatalogBackupName(time: try march(6, 9), catalogNumber: 1, annotationCount: 100)
    #expect(try Set(#require(keep(earlier + busyDay + [next]).last)) == Set(earlier.dropFirst() + [busyDay[15], next]))
}

/// Another label for each photo leaves as many as before, so their number doesn't show the mistake.
@Test(arguments: [100, 100_000])
func aBackupAfterAMistakeLeavesTheOneBeforeIt(countAfter: Int) throws {
    let morning = CatalogBackupName(time: try march(5, 8), catalogNumber: 1, annotationCount: 100)
    let after = try (10...12).map { CatalogBackupName(time: try march(5, $0), catalogNumber: 1, annotationCount: countAfter) }
    #expect(keep([morning] + after).allSatisfy { $0.contains(morning) })
}

/// 6 and 8 in the evening are two days in UTC, and 8 in the evening is the same day there as the
/// next morning. The last backup of the evening is the one to keep.
@Test func aDayBeginsAtTheUsersMidnight() throws {
    let times = [try march(1, 18), try march(1, 20), try march(2, 9)]
    let backups = times.map { CatalogBackupName(time: $0, catalogNumber: 1, annotationCount: 100) }
    #expect(keep(backups).map { $0.map(\.time) } == [[times[0]], [times[0], times[1]], [times[1], times[2]]])
}

/// The clock was set back from 8 in the evening to noon. How old the one from the evening really is
/// can't be known, so it goes, as those from later days do.
@Test func aBackupFromLaterTheSameDayGoesFirst() throws {
    let (morning, evening) = (try march(1, 9), try march(1, 20))
    let backups = [morning, evening, try march(1, 12)].map {
        CatalogBackupName(time: $0, catalogNumber: 1, annotationCount: 100)
    }
    #expect(keep(backups).last == [backups[0], backups[2]])
}

/// Any number of backups a day, at any time and also after days without one, while labels come and
/// go. The clocks change on March 14. Each deletion only knows what the ones before have left.
@Test(arguments: UInt64(0)..<60)
func theLastBackupOfEachOfFiveDaysIsAlwaysThere(seed: UInt64) throws {
    var random = SplitMix64(seed: seed)
    var (time, count) = (try march(1, 0), 1_000)
    let all = (0..<80).map { _ in
        time += Bool.random(using: &random)
            ? .random(in: 1...7_200, using: &random) : .random(in: 3_600...200_000, using: &random)
        count = max(0, count + .random(in: -400...400, using: &random))
        return CatalogBackupName(time: time, catalogNumber: 1, annotationCount: count)
    }
    for (index, kept) in keep(all).enumerated() {
        let made = all[...index]
        let days = Dictionary(grouping: made) { newYork.startOfDay(for: $0.time) }
        let newest = days.sorted { $0.key > $1.key }.prefix(5).compactMap { $0.value.max { $0.time < $1.time } }
        let fullest = made.max { ($0.annotationCount ?? 0, $0.time) < ($1.annotationCount ?? 0, $1.time) }
        let ofToday = made.filter { newYork.isDate($0.time, inSameDayAs: made[index].time) }
        #expect(Set(kept) == Set(newest + ofToday + [fullest].compactMap(\.self)))
    }
}
