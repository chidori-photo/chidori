// Covers when a check is due in features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain

private let now: Int64 = 1_800_000_000_000
private let hour: Int64 = 60 * 60 * 1_000

private func dueCheck(
    lastRescanAt: Int64?,
    lastEnd: RescanSchedule.LastEnd = .finished
) -> RescanSchedule.Check {
    RescanSchedule(lastRescanAt: lastRescanAt, lastEnd: lastEnd).dueCheck(at: now)
}

@Test func aCheckOfAllFoldersIsDueAfterADayOrIfThereWasNone() {
    #expect(dueCheck(lastRescanAt: nil) == .allFolders(goingOnSince: nil))
    #expect(dueCheck(lastRescanAt: now - 24 * hour) == .allFolders(goingOnSince: now))
}

@Test func withinADayOnlyPhotosWithoutFingerprintsAreRead() {
    #expect(dueCheck(lastRescanAt: now - 24 * hour + 1) == .fingerprints(until: now + 1))
    #expect(dueCheck(lastRescanAt: now) == .fingerprints(until: now + 24 * hour))
}

@Test func aCheckThatWasCutShortIsDueSoonAndGoesOn() {
    let start = now - hour
    #expect(dueCheck(lastRescanAt: now - 2 * hour, lastEnd: .cutShort(startedAt: start)) == .allFolders(goingOnSince: start))
}

/// Folders that were looked at since the check became due are done, also after quitting. If
/// they had to be looked at again after a while, it might never finish.
@Test func theDailyCheckGoesOnHoweverLongItTakes() {
    #expect(dueCheck(lastRescanAt: now - 30 * hour) == .allFolders(goingOnSince: now - 6 * hour))
    #expect(dueCheck(lastRescanAt: now - 1_000 * hour) == .allFolders(goingOnSince: now - 976 * hour))
    #expect(dueCheck(lastRescanAt: now, lastEnd: .cutShort(startedAt: now - 1_000 * hour))
        == .allFolders(goingOnSince: now - 1_000 * hour))
}

/// Whatever else would make it due.
@Test(arguments: [nil, now - 100 * hour, now - hour])
func aCheckIStoppedIsDueADayLater(lastRescanAt: Int64?) {
    func check(stoppedAt time: Int64) -> RescanSchedule.Check {
        dueCheck(lastRescanAt: lastRescanAt, lastEnd: .givenUp(at: time))
    }
    #expect(check(stoppedAt: now) == .none)
    #expect(check(stoppedAt: now - 24 * hour + 1) == .none)
    guard case .allFolders = check(stoppedAt: now - 24 * hour) else {
        Issue.record("No check of all folders is due")
        return
    }
}

/// Only a clock that was set back since leaves such times. Waiting until it
/// catches up could take years.
@Test func aCheckIsDueIfTheSavedTimeIsInTheFuture() {
    #expect(dueCheck(lastRescanAt: now + 1) == .allFolders(goingOnSince: nil))
    #expect(dueCheck(lastRescanAt: .max) == .allFolders(goingOnSince: nil))
    #expect(dueCheck(lastRescanAt: now, lastEnd: .givenUp(at: now + 1)) == .allFolders(goingOnSince: nil))
    #expect(dueCheck(lastRescanAt: now, lastEnd: .cutShort(startedAt: now + 1)) == .allFolders(goingOnSince: nil))
    #expect(dueCheck(lastRescanAt: .min) == .allFolders(goingOnSince: .min + 24 * hour))
}
