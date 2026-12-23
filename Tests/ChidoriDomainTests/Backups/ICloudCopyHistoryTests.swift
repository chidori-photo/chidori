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
