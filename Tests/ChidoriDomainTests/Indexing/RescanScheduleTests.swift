// Covers when a check is due in features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain

private let now: Int64 = 1_800_000_000_000
private let hour: Int64 = 60 * 60 * 1_000

@Test func aCheckIsDueAfterADayOrIfThereWasNone() {
    #expect(RescanSchedule(lastRescanAt: nil).isDue(at: now))
    #expect(RescanSchedule(lastRescanAt: now - 24 * hour).isDue(at: now))
    #expect(!RescanSchedule(lastRescanAt: now - 24 * hour + 1).isDue(at: now))
    #expect(!RescanSchedule(lastRescanAt: now).isDue(at: now))
}

@Test func aCheckIsDueSoonerForNewPhotosOrIfTheLastOneWasCutShort() {
    #expect(RescanSchedule(lastRescanAt: now - hour, hasNewPhotos: true).isDue(at: now))
    #expect(RescanSchedule(lastRescanAt: now - hour, lastEnd: .cutShort).isDue(at: now))
}

/// Whatever else would make it due.
@Test(arguments: [nil, now - 100 * hour, now - hour])
func aCheckIStoppedIsDueADayLater(lastRescanAt: Int64?) {
    func isDue(stoppedAt time: Int64) -> Bool {
        RescanSchedule(
            lastRescanAt: lastRescanAt, hasNewPhotos: true, lastEnd: .givenUp(at: time)
        ).isDue(at: now)
    }
    #expect(!isDue(stoppedAt: now))
    #expect(!isDue(stoppedAt: now - 24 * hour + 1))
    #expect(isDue(stoppedAt: now - 24 * hour))
}

/// Only a clock that was set back since leaves such times. Waiting until it
/// catches up could take years.
@Test func aCheckIsDueIfTheSavedTimeIsInTheFuture() {
    #expect(RescanSchedule(lastRescanAt: now + 1).isDue(at: now))
    #expect(RescanSchedule(lastRescanAt: now, lastEnd: .givenUp(at: now + 1)).isDue(at: now))
    #expect(RescanSchedule(lastRescanAt: .min).isDue(at: now))
}
