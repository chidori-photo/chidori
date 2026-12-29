// Covers when a check is due in features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain

private let now: Int64 = 1_800_000_000_000
private let hour: Int64 = 60 * 60 * 1_000

private func dueCheck(
    lastRescanAt: Int64?,
    lastDailyAt: Int64? = now - hour,
    lastEnd: RescanSchedule.LastEnd = .finished
) -> RescanSchedule.Check {
    RescanSchedule(lastRescanAt: lastRescanAt, lastDailyAt: lastDailyAt, lastEnd: lastEnd).dueCheck(at: now)
}

@Test func aCheckOfAllFoldersIsDueAfterFourHoursOrIfThereWasNone() {
    #expect(dueCheck(lastRescanAt: nil) == .allFolders(goingOnSince: nil, isDaily: false))
    #expect(dueCheck(lastRescanAt: now - 4 * hour) == .allFolders(goingOnSince: now - 4 * hour, isDaily: false))
}

@Test func inBetweenOnlyPhotosWithoutFingerprintsAreRead() {
    #expect(dueCheck(lastRescanAt: now - 4 * hour + 1) == .fingerprints(until: now + 1))
    #expect(dueCheck(lastRescanAt: now) == .fingerprints(until: now + 4 * hour))
}

/// However short ago the last one was.
@Test func aCheckIsDueOnceIOpenChidori() {
    #expect(dueCheck(lastRescanAt: now - 1, lastEnd: .notYet) == .allFolders(goingOnSince: now - 1, isDaily: false))
}

/// No two of them are more than a day apart while chidori stays open.
@Test func onceADayTheCheckReadsAllLabeledTwins() {
    for (lastDailyAt, isDaily) in [
        (nil, true), (now - 20 * hour, true), (now - 20 * hour + 1, false), (now, false), (now + 1, true),
        (Int64.min, true),
    ] {
        #expect(dueCheck(lastRescanAt: now - 5 * hour, lastDailyAt: lastDailyAt)
            == .allFolders(goingOnSince: now - 5 * hour, isDaily: isDaily), "\(lastDailyAt ?? 0)")
    }
}

@Test func aCheckThatWasCutShortIsDueSoonAndGoesOn() {
    let start = now - hour
    #expect(dueCheck(lastRescanAt: now - 2 * hour, lastEnd: .cutShort(startedAt: start))
        == .allFolders(goingOnSince: start, isDaily: false))
}

/// Folders that were listed since the last check ended are done, also after quitting. If
/// they had to be listed again after a while, it might never finish.
@Test func aCheckGoesOnHoweverLongItTakes() {
    #expect(dueCheck(lastRescanAt: now - 1_000 * hour) == .allFolders(goingOnSince: now - 1_000 * hour, isDaily: false))
    #expect(dueCheck(lastRescanAt: now, lastEnd: .cutShort(startedAt: now - 1_000 * hour))
        == .allFolders(goingOnSince: now - 1_000 * hour, isDaily: false))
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
    let anew = RescanSchedule.Check.allFolders(goingOnSince: nil, isDaily: false)
    #expect(dueCheck(lastRescanAt: now + 1) == anew)
    #expect(dueCheck(lastRescanAt: .max) == anew)
    #expect(dueCheck(lastRescanAt: now + 1, lastEnd: .givenUp(at: now + 1)) == anew)
    #expect(dueCheck(lastRescanAt: now, lastEnd: .cutShort(startedAt: now + 1)) == anew)
    #expect(dueCheck(lastRescanAt: .min) == .allFolders(goingOnSince: .min, isDaily: false))
}
