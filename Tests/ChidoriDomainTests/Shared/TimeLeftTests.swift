// Covers how long something still takes, in features/catalog/catalog-backup.feature.
import Testing
@testable import ChidoriDomain

/// A task that is worked on second by second.
private struct Work {
    var estimate = TimeLeftEstimate()
    var time = Duration.seconds(1_000)
    var done = 0.0
    /// What was shown after each second, without repeating it.
    var shown: [Int?] = []

    /// Works for so many seconds with a speed that makes the whole task take `total` seconds.
    /// - Parameter pause: How many seconds are between two notes.
    mutating func go(_ seconds: Int, total: Double, pause: Int = 1) {
        for _ in 0..<(seconds / pause) {
            time += .seconds(pause)
            done = min(1, done + Double(pause) / total)
            estimate.note(done: done, at: time)
            if shown.last != .some(minutes) { shown.append(minutes) }
        }
    }

    var minutes: Int? { estimate.timeLeft(at: time)?.minutes }
}

@Test(arguments: [
    (0, 0), (59, 0), (60, 1), (89, 1), (100, 2), (250, 4), (280, 5), (440, 5), (460, 10), (1_100, 20), (1_700, 30),
    (3_200, 50), (3_400, 60), (5_300, 60), (5_500, 120), (10_800, 180),
] as [(Double, Int)])
func timesAreRoundedAsPeopleSayThem(seconds: Double, minutes: Int) {
    #expect(TimeLeft(seconds: seconds).minutes == minutes)
}

@Test func aSteadyTaskCountsDownOnceItsSpeedIsKnown() {
    var work = Work()
    work.go(9, total: 300)
    #expect(work.shown == [nil], "too early")
    work.go(291, total: 300)
    #expect(work.shown == [nil, 5, 4, 3, 2, 1, 0])
}

@Test func thereIsNoTimeBeforeTheSpeedIsSteady() {
    var work = Work()
    // It gets twice as fast every few seconds.
    for step in 0..<5 { work.go(3, total: 10_000 / Double(1 << step)) }
    #expect(work.shown == [nil])
    work.go(40, total: 600)
    #expect(work.minutes == 10)
}

/// - Parameter total: How long the whole task would take with the new speed.
@Test(arguments: [(300, 2), (1_200, 10), (4_800, 30)] as [(Double, Int)])
func aFasterOrSlowerTaskGetsATimeThatFits(total: Double, minutes: Int) {
    var work = Work()
    work.go(300, total: 600)
    #expect(work.minutes == 5)
    work.go(30, total: total)
    #expect(work.minutes == minutes)
    let left = (1 - work.done) * total
    #expect(work.minutes.map { abs(Double($0) * 60 - left) <= left / 3 } == true)
}

/// Every few seconds the task is a third faster or slower.
@Test(arguments: [2, 3, 5, 7])
func aTaskWhoseSpeedGoesUpAndDownNeverJumpsBackAndForth(change: Int) {
    var work = Work()
    for step in 0..<(1_800 / change) { work.go(change, total: step.isMultiple(of: 2) ? 900 : 1_800) }
    let times = work.shown.compactMap(\.self)
    #expect(times.count > 5)
    #expect(times == times.sorted(by: >))
    #expect(work.shown.dropFirst().allSatisfy { $0 != nil })
}

@Test func whileNothingGetsDoneThereIsNoTime() {
    var work = Work()
    work.go(60, total: 600)
    #expect(work.minutes == 10)
    work.time += .seconds(10)
    #expect(work.minutes == 10, "a short break is nothing")
    work.time += .seconds(1)
    #expect(work.minutes == nil)

    // The time of the pause isn't part of the speed afterwards.
    work.time += .seconds(500)
    work.shown = []
    work.go(8, total: 600)
    #expect(work.shown == [nil])
    work.go(20, total: 600)
    #expect(work.shown == [nil, 10] || work.shown == [nil, 9])
}

/// Such as a slow NAS, which needs 12 seconds for each part that chidori sends.
@Test func longBreaksBetweenLargePartsAreNoPause() {
    var work = Work()
    work.go(120, total: 1_200, pause: 12)
    #expect(work.shown == [nil, 20])
    work.time += .seconds(36)
    #expect(work.minutes == 20)
    work.time += .seconds(1)
    #expect(work.minutes == nil)
}

/// The clock that chidori uses for this stands still meanwhile. With another one, it would be a pause.
@Test func theTimeAfterASleepIsAsBefore() {
    var (asleep, awake) = (Work(), Work())
    for hours in [0, 8] {
        asleep.go(120, total: 600)
        awake.go(120, total: 600)
        if hours > 0 { asleep.time += .seconds(hours * 3_600) }
    }
    #expect(asleep.minutes == nil)
    #expect(awake.minutes == 5)
    asleep.go(30, total: 600)
    #expect(asleep.minutes == 5)
}

/// The last folders of a check can be much larger than the others.
@Test func theLastPartTakesNoNegativeTimeAndNoSeconds() {
    var work = Work()
    work.go(598, total: 600)
    #expect(work.minutes == 0)
    work.go(4, total: 600)
    #expect(work.done == 1 && work.minutes == 0)
    work.go(20, total: 600)
    #expect(work.minutes == 0)
}

/// Such as a check of folders that are read hundreds of times a second.
@Test func aThousandNotesASecondGiveTheSameTime() {
    var work = Work()
    for number in 1...120_000 {
        work.estimate.note(done: Double(number) / 600_000, at: .milliseconds(number))
    }
    #expect(work.estimate.timeLeft(at: .seconds(120))?.minutes == 10)
    #expect(Mirror(reflecting: work.estimate).children.contains { ($0.value as? [(time: Duration, done: Double)])?.count ?? 99 < 40 })
}

@Test func aLongerWindowNeedsMoreTimeForAFirstEstimate() {
    var work = Work(estimate: TimeLeftEstimate(window: .seconds(300)))
    work.go(100, total: 6_000)
    #expect(work.shown == [nil])
    work.go(1, total: 6_000)
    #expect(work.shown == [nil, 120])
}
