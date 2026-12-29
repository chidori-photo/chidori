// Covers how far a backup is, in features/catalog/catalog-backup.feature.
import Testing
@testable import ChidoriDomain

private let everywhere = Set(CatalogBackupStep.allCases)
private let onNAS: Set<CatalogBackupStep> = [.preparing, .sending, .readingBack]
private let onlyICloud: Set<CatalogBackupStep> = [.preparing, .copyingToICloud]

private let slowReading: [CatalogBackupStep: Double] = [.sending: 40, .readingBack: 500]

private extension CatalogBackupMeter {
    /// Does all of a step in ten parts, which take a second each, and returns the percentages.
    mutating func run(_ step: CatalogBackupStep, from start: Int, until last: Int = 10) -> [Int] {
        begin(step, at: .seconds(start))
        return (0...last).compactMap { part in
            advance(to: Double(part) / 10, at: .seconds(start + part))
            let progress = progress(at: .seconds(start + part))
            #expect(progress?.step == step)
            return progress?.percent
        }
    }
}

@Test(arguments: [everywhere, onNAS, onlyICloud], [[:], slowReading])
func theProgressOfABackupGoesFromStartToEndWithoutGoingBack(
    steps: Set<CatalogBackupStep>, lastTimes: [CatalogBackupStep: Double]
) {
    var meter = CatalogBackupMeter(steps: steps, lastTimes: lastTimes)
    #expect(meter.progress(at: .zero) == nil)
    var percents: [Int] = []
    for (number, step) in CatalogBackupStep.allCases.filter(steps.contains).enumerated() {
        percents += meter.run(step, from: number * 10)
    }
    #expect(percents.first == 0)
    #expect(percents == percents.sorted())
    #expect(percents.last == 99, "it isn't over")
}

/// What there is to do on the Mac takes seconds, and the NAS minutes.
@Test func inTheFirstBackupSendingAndCheckingHaveHalfTheBarEach() throws {
    var meter = CatalogBackupMeter(steps: onNAS)
    #expect(try #require(meter.run(.preparing, from: 0).last) <= 7)
    #expect((52...54).contains(try #require(meter.run(.sending, from: 20).last)))
    #expect((76...77).contains(try #require(meter.run(.readingBack, from: 30, until: 5).last)))
}

@Test func eachStepOnTheNASHasThePartOfTheBarThatItNeededLastTime() {
    // With the 20 seconds that preparing always counts for, that makes 100.
    var meter = CatalogBackupMeter(steps: onNAS, lastTimes: [.sending: 56, .readingBack: 24])
    #expect(meter.run(.preparing, from: 0).last == 20)
    #expect(meter.run(.sending, from: 20, until: 5).last == 48)
    #expect(meter.run(.sending, from: 25).last == 76)
}

/// Nobody counts what is done while the catalog is copied on the Mac and the copy is checked.
@Test func aStepThatNeverSaysHowFarItIsHasItsPartOfTheBarAllTheSame() {
    var meter = CatalogBackupMeter(steps: onNAS, lastTimes: [.sending: 40, .readingBack: 20])
    let percents = CatalogBackupStep.allCases.filter(onNAS.contains).enumerated().map { number, step in
        meter.begin(step, at: .seconds(number * 10))
        return meter.progress(at: .seconds(number * 10))?.percent
    }
    #expect(percents == [0, 25, 75])
}

/// Such as a file that is larger than expected.
@Test func aStepThatSaysSomethingOddStaysInItsPartOfTheBar() {
    var meter = CatalogBackupMeter(steps: [.sending, .readingBack], lastTimes: [.sending: 10, .readingBack: 10])
    #expect(meter.run(.sending, from: 0, until: 8).last == 40)
    meter.advance(to: 0.1, at: .seconds(9))
    #expect(meter.progress(at: .seconds(9))?.percent == 40)
    meter.advance(to: 3, at: .seconds(10))
    #expect(meter.progress(at: .seconds(10))?.percent == 50)
}

/// A backup of a small catalog takes no time that can be measured.
@Test func aStepThatTookNoTimeStillHasAPartOfTheBar() {
    var meter = CatalogBackupMeter(steps: [.sending, .readingBack], lastTimes: [.sending: 0, .readingBack: 0])
    #expect(meter.run(.sending, from: 0).last == 50)
}

@Test func howLongSendingAndReadingBackTookIsMeasured() {
    var meter = CatalogBackupMeter(steps: everywhere)
    meter.begin(.preparing, at: .seconds(100))
    #expect(meter.timesOnNAS(at: .seconds(104)) == [:])
    meter.begin(.sending, at: .seconds(104))
    // Saying it again changes nothing.
    meter.begin(.sending, at: .seconds(110))
    meter.begin(.readingBack, at: .seconds(304))
    #expect(meter.timesOnNAS(at: .seconds(404)) == [.sending: 200, .readingBack: 100])
    meter.begin(.copyingToICloud, at: .seconds(404))
    #expect(meter.timesOnNAS(at: .seconds(500)) == [.sending: 200, .readingBack: 100])
}

/// The rest of the bar then belongs to iCloud Drive, whether the copy on the Mac is there or not.
/// - Parameter step: Nil if the NAS wasn't even there.
@Test(arguments: [nil, .sending, .readingBack] as [CatalogBackupStep?])
func afterAProblemOnTheNASTheBarGoesOnWithoutGoingBack(step: CatalogBackupStep?) throws {
    var meter = CatalogBackupMeter(steps: everywhere)
    var percents: [Int] = []
    if let step {
        let steps = CatalogBackupStep.allCases.prefix { $0 != step }
        percents = steps.enumerated().flatMap { meter.run($1, from: $0 * 10) }
        percents += meter.run(step, from: 50, until: 5)
    }

    meter.giveUpNAS()
    #expect(meter.progress(at: .seconds(56)) == nil)
    meter.advance(to: 1, at: .seconds(56))
    #expect(meter.progress(at: .seconds(56)) == nil, "nothing is being done")

    let rest: [CatalogBackupStep] = step == nil ? [.preparing, .copyingToICloud] : [.copyingToICloud]
    for (number, step) in rest.enumerated() { percents += meter.run(step, from: 60 + number * 10) }
    #expect(percents == percents.sorted())
    #expect(percents.last == 99)
    if step == nil {
        #expect(try #require(percents.suffix(11).first) == 95, "nothing is kept free for the NAS")
    }
}

/// The Mac is so fast that its speed says nothing about the NAS, and macOS tells nothing.
@Test func onlyTheStepsOnTheNASHaveATime() {
    var meter = CatalogBackupMeter(steps: everywhere)
    var stepsWithTime: Set<CatalogBackupStep> = []
    for (number, step) in CatalogBackupStep.allCases.enumerated() {
        meter.begin(step, at: .seconds(number * 100))
        if step == .sending {
            #expect(meter.progress(at: .seconds(number * 100))?.timeLeft == nil, "the Mac's speed doesn't count")
        }
        for part in 1...100 {
            let time = Duration.seconds(number * 100 + part)
            meter.advance(to: Double(part) / 100, at: time)
            if meter.progress(at: time)?.timeLeft != nil { stepsWithTime.insert(step) }
        }
    }
    #expect(stepsWithTime == [.sending, .readingBack])
}

/// Sending took 800 seconds last time and reading back 400. Sending is twice as fast today, so
/// reading back probably is too.
@Test func theTimeIsAboutTheWholeBackup() {
    var meter = CatalogBackupMeter(
        steps: onNAS, lastTimes: [.sending: 800, .readingBack: 400])
    meter.begin(.sending, at: .zero)
    for part in 1...50 { meter.advance(to: Double(part) / 100, at: .seconds(part * 4)) }
    // 200 seconds of sending are left, and 200 of reading back.
    #expect(meter.progress(at: .seconds(200))?.timeLeft?.minutes == 5)
    #expect(meter.progress(at: .seconds(220))?.timeLeft == nil, "the NAS doesn't answer")
}

/// While the user scrolls, a backup stands still for two seconds after every 8 parts, which is no
/// pause of the NAS. The settings look twice a second.
/// - Parameter partTime: How many milliseconds one of the 170 parts takes, there or back.
@Test(arguments: [100, 200, 900])
func aBackupThatMakesWayAgainAndAgainHasASteadyTime(partTime: Int) throws {
    var meter = CatalogBackupMeter(steps: onNAS)
    let total = 2 * (170 * partTime + 170 / 8 * 2_000)
    var now = 0
    var percents: [Int] = []
    func look(until end: Int) {
        while now < end {
            let progress = meter.progress(at: .milliseconds(now))
            percents.append(progress?.percent ?? 0)
            if now > 15_000 {
                let minutes = Double(total - now) / 60_000
                #expect(progress?.timeLeft.map { abs(Double($0.minutes) - minutes) <= 1.5 } == true, "after \(now) ms")
            }
            now = min(end, now + 500)
        }
    }
    for step in [CatalogBackupStep.sending, .readingBack] {
        meter.begin(step, at: .milliseconds(now))
        for part in 1...170 {
            look(until: now + partTime)
            meter.advance(to: Double(part) / 170, at: .milliseconds(now))
            if part.isMultiple(of: 8) { look(until: now + 2_000) }
        }
    }
    #expect(now == total)
    #expect(percents == percents.sorted())
}
