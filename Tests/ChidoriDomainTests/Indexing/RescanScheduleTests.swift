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
    #expect(dueCheck(lastRescanAt: nil) == .allFolders)
    #expect(dueCheck(lastRescanAt: now - 24 * hour) == .allFolders)
}

@Test func withinADayOnlyNewPhotosAreChecked() {
    #expect(dueCheck(lastRescanAt: now - 24 * hour + 1) == .newPhotos(since: now - 24 * hour + 1))
    #expect(dueCheck(lastRescanAt: now) == .newPhotos(since: now))
}

@Test func aCheckThatWasCutShortIsDueSoon() {
    #expect(dueCheck(lastRescanAt: now - hour, lastEnd: .cutShort) == .allFolders)
}

/// Whatever else would make it due.
@Test(arguments: [nil, now - 100 * hour, now - hour])
func aCheckIStoppedIsDueADayLater(lastRescanAt: Int64?) {
    func check(stoppedAt time: Int64) -> RescanSchedule.Check {
        dueCheck(lastRescanAt: lastRescanAt, lastEnd: .givenUp(at: time))
    }
    #expect(check(stoppedAt: now) == .none)
    #expect(check(stoppedAt: now - 24 * hour + 1) == .none)
    #expect(check(stoppedAt: now - 24 * hour) == .allFolders)
}

/// Only a clock that was set back since leaves such times. Waiting until it
/// catches up could take years.
@Test func aCheckIsDueIfTheSavedTimeIsInTheFuture() {
    #expect(dueCheck(lastRescanAt: now + 1) == .allFolders)
    #expect(dueCheck(lastRescanAt: now, lastEnd: .givenUp(at: now + 1)) == .allFolders)
    #expect(dueCheck(lastRescanAt: .min) == .allFolders)
}
