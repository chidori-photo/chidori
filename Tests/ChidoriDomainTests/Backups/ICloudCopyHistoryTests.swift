// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func day(_ number: Double) -> Date { start + number * 24 * 60 * 60 }

@Test func theCopyThatHasWaitedLongestCounts() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: start)
    history.add(copyFrom: day(0.9))
    #expect(!history.isOverdue(at: day(0.95)))
    // None was ever uploaded.
    #expect(history.isOverdue(at: day(1)))

    history.update(uploaded: [start], waiting: [day(0.9)], at: day(1))
    #expect(history.lastUploaded == start)
    #expect(!history.isOverdue(at: day(1)))
    history.add(copyFrom: day(3.5))
    #expect(!history.isOverdue(at: day(3.8)))
    #expect(history.isOverdue(at: day(3.9)))
}

/// Back Up Now a few times removes older copies that are still waiting.
@Test func removingACopyDoesNotHideThatUploadsAreStuck() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: start)
    history.add(copyFrom: day(1))
    history.update(uploaded: [start], waiting: [day(1)], at: day(1))

    history.update(uploaded: [start], waiting: [day(6)], at: day(6))

    #expect(history.waitingSince == day(1))
    #expect(history.isOverdue(at: day(6)))
}

/// Uploads can finish in another order. What an uploaded copy holds is safe, so
/// an older one doesn't matter any more.
@Test func onlyCopiesNewerThanTheLastUploadedOneAreWaitedFor() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: start)

    history.update(uploaded: [day(1)], waiting: [start, day(2)], at: day(2))
    #expect(history.waitingSince == day(2))

    history.update(uploaded: [day(1), day(2)], waiting: [start], at: day(2))
    #expect(history.waitingSince == nil)
    #expect(!history.isOverdue(at: day(2)))
}

@Test func aClockThatWasAheadWhenItWasTurnedOnDoesNotWarnForever() {
    var history = ICloudCopyHistory(turnedOn: day(400))
    history.add(copyFrom: start)

    history.update(uploaded: [start], waiting: [], at: day(0.1))

    #expect(history.lastUploaded == start)
    #expect(!history.isOverdue(at: day(0.1)))
}

@Test func whatIsOffIsNeverDueOrOverdue() {
    var history = ICloudCopyHistory(lastCopy: start, waitingSince: start)
    history.update(uploaded: [start], waiting: [], at: day(1))
    #expect(history.lastUploaded == nil)
    #expect(!history.isDue(at: day(9)))
    #expect(!history.isOverdue(at: day(9)))
}

@Test func turningCopiesOnAgainGoesOnWithTheHistory() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: day(1), took: 2)
    history.turnOff(at: day(1.2))
    #expect(!history.isDue(at: day(9)))

    history.turnOn(at: day(1.5))
    #expect(!history.isDue(at: day(1.9)))
    #expect(history.isDue(at: day(2)))
    #expect(history.copyDuration == 2)
    // macOS uploaded it while the copies were off, or does so now.
    history.update(uploaded: [day(1)], waiting: [], at: day(1.6))
    #expect(history.lastUploaded == day(1))
    #expect(history.waitingSince == nil)
}

/// Neither copies nor uploads were missing while they were off.
@Test func afterTurningCopiesOnAgainThereIsADayForTheNextOne() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: start)
    history.update(uploaded: [start], waiting: [], at: start)
    history.turnOff(at: day(1))
    history.turnOn(at: day(30))
    #expect(!history.isOverdue(at: day(30.9)))
    #expect(history.isOverdue(at: day(31.1)))
}

/// Why copies in iCloud Drive are overdue.
enum MissingCopy: CaseIterable {
    case noneWasMade, noneWasUploaded, theNextOneWasNotMade, theNextOneWasNotUploaded

    /// It is overdue from day 5 on.
    var history: ICloudCopyHistory {
        switch self {
        case .noneWasMade: ICloudCopyHistory(turnedOn: day(4))
        case .noneWasUploaded: ICloudCopyHistory(turnedOn: start, lastCopy: day(4.5), waitingSince: day(4))
        case .theNextOneWasNotMade: ICloudCopyHistory(turnedOn: start, lastCopy: day(2), lastUploaded: day(2))
        case .theNextOneWasNotUploaded:
            ICloudCopyHistory(turnedOn: start, lastCopy: day(4.5), lastUploaded: day(1), waitingSince: day(2))
        }
    }
}

@Test(arguments: MissingCopy.allCases, [0, 0.001, 60])
func whatWasOverdueWhenCopiesWereTurnedOffIsOverdueWhenTheyAreOnAgain(missing: MissingCopy, daysOff: Double) {
    var history = missing.history
    #expect(!history.isOverdue(at: day(4.9)))
    #expect(history.isOverdue(at: day(5)))
    history.turnOff(at: day(5))
    #expect(!history.isOverdue(at: day(5)))
    history.turnOn(at: day(5 + daysOff))
    #expect(history.isOverdue(at: day(5 + daysOff)))
    #expect(history.isOverdue(at: day(5.9 + daysOff)))
}

/// Half a day before the warning, they are half a day before it afterwards too.
@Test(arguments: MissingCopy.allCases, [0.001, 60])
func onlyTheTimeThatCopiesWereOffDoesNotCount(missing: MissingCopy, daysOff: Double) {
    var history = missing.history
    history.turnOff(at: day(4.5))
    history.turnOn(at: day(4.5 + daysOff))
    #expect(!history.isOverdue(at: day(4.9 + daysOff)))
    #expect(history.isOverdue(at: day(5.1 + daysOff)))
}

/// It says nothing about whether uploads work now.
@Test func anUploadFromBeforeCopiesWereOffGivesTheNextOneNoMoreThanADay() {
    var history = ICloudCopyHistory(turnedOn: start)
    history.add(copyFrom: start)
    history.update(uploaded: [start], waiting: [], at: start)
    history.turnOff(at: day(0.1))
    history.turnOn(at: day(90))
    history.add(copyFrom: day(90))
    #expect(!history.isOverdue(at: day(90.9)))
    #expect(history.isOverdue(at: day(91.1)))

    // Once a new one is uploaded, the next has three days again.
    history.update(uploaded: [start, day(90)], waiting: [], at: day(91.1))
    #expect(!history.isOverdue(at: day(91.1)))
    history.add(copyFrom: day(91.5))
    #expect(!history.isOverdue(at: day(94.4)))
    #expect(history.isOverdue(at: day(94.6)))
}

/// Like every other backup, also if the copies were off for a moment since.
@Test func anUploadedCopyCountsForThreeDays() {
    var history = ICloudCopyHistory(turnedOn: start, lastCopy: day(9), lastUploaded: day(9))
    history.turnOff(at: day(9.5))
    history.turnOn(at: day(9.501))
    history.add(copyFrom: day(10))
    #expect(!history.isOverdue(at: day(11.9)))
    #expect(history.isOverdue(at: day(12.1)))
}

/// The names of the copies have no fractions of a second, but the time of the switch has.
@Test func theUploadOfTheFirstCopyIsNotFromBeforeTheSwitch() {
    var history = ICloudCopyHistory(turnedOn: start + 0.5)
    history.add(copyFrom: start + 0.6)
    history.update(uploaded: [start], waiting: [], at: day(0.1))
    #expect(history.lastUploaded == start)
    #expect(history.waitingSince == nil)
    history.add(copyFrom: day(2))
    #expect(!history.isOverdue(at: day(4.9)))
    #expect(history.isOverdue(at: day(5.1)))
}

/// The warning from before it is about a copy that isn't missing any more.
@Test func aCopyThatEndsAfterCopiesWereTurnedOffIsNotMissingLater() {
    var history = MissingCopy.theNextOneWasNotMade.history
    history.turnOff(at: day(6))
    history.add(copyFrom: day(6))
    history.turnOn(at: day(60))
    #expect(!history.isOverdue(at: day(60.9)))
    #expect(history.isOverdue(at: day(61.1)))

    // But that says nothing about the uploads.
    history = MissingCopy.theNextOneWasNotUploaded.history
    history.turnOff(at: day(6))
    history.add(copyFrom: day(6))
    history.turnOn(at: day(60))
    #expect(history.isOverdue(at: day(60)))
}

@Test func timesFromTheFutureAreForgottenWhenCopiesAreTurnedOn() {
    var history = ICloudCopyHistory(lastCopy: day(400), copyDuration: 2, lastUploaded: day(399), waitingSince: day(400))
    history.turnOn(at: start)
    #expect(history == ICloudCopyHistory(turnedOn: start))
}
