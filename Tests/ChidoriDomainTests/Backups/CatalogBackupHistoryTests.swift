// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
@testable import ChidoriDomain

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 60 * 60

@Test func aBackupIsDueAfterADayOrIfThereIsNone() {
    #expect(CatalogBackupHistory().isDue(at: now))
    #expect(CatalogBackupHistory(lastBackup: now - 24 * hour).isDue(at: now))
    #expect(!CatalogBackupHistory(lastBackup: now - 23.9 * hour).isDue(at: now))
    #expect(!CatalogBackupHistory(lastBackup: now).isDue(at: now))
}

@Test func backupsAreOverdueAfterThreeDays() {
    #expect(!CatalogBackupHistory(lastBackup: now - 71 * hour, folderChosen: now - 900 * hour).isOverdue(at: now))
    #expect(CatalogBackupHistory(lastBackup: now - 73 * hour).isOverdue(at: now))
}

@Test func theFirstBackupIsOverdueAfterADay() {
    #expect(!CatalogBackupHistory().isOverdue(at: now))
    #expect(!CatalogBackupHistory(folderChosen: now - 23 * hour).isOverdue(at: now))
    #expect(CatalogBackupHistory(folderChosen: now - 25 * hour).isOverdue(at: now))
}

/// After the clock was set back, a time in the future says nothing about the
/// real age. Waiting until the clock catches up could take years.
@Test func aTimeInTheFutureCountsAsTooOld() {
    #expect(CatalogBackupHistory(lastBackup: now + hour).isDue(at: now))
    #expect(CatalogBackupHistory(lastBackup: now + hour).isOverdue(at: now))
    #expect(CatalogBackupHistory(folderChosen: now + hour).isOverdue(at: now))
}

/// Nothing was missed while they were switched off.
@Test func afterSwitchingOnAgainThereIsADayForTheNextBackup() {
    var history = CatalogBackupHistory(lastBackup: now, folderChosen: now - 900 * hour)
    history.switchOff(at: now + hour)
    #expect(history.isOff)
    let on = now + 900 * hour
    history.switchOn(at: on)
    #expect(!history.isOff)
    #expect(history.isDue(at: on))
    #expect(!history.isOverdue(at: on + 23 * hour))
    #expect(history.isOverdue(at: on + 25 * hour))
}

/// Whether they were off for a moment or for months, and also if there was never a backup.
@Test(arguments: [0, 1, 900 * 3_600] as [TimeInterval], [-73 * 3_600, nil] as [TimeInterval?])
func whatWasOverdueWhenItWasSwitchedOffIsOverdueWhenItIsOnAgain(offFor: TimeInterval, lastBackup: TimeInterval?) {
    var history = CatalogBackupHistory(lastBackup: lastBackup.map { now + $0 }, folderChosen: now - 900 * hour)
    #expect(history.isOverdue(at: now))
    history.switchOff(at: now)
    let on = now + offFor
    history.switchOn(at: on)
    #expect(history.isOverdue(at: on))
    #expect(history.isOverdue(at: on + 23 * hour))
    history.add(backupFrom: on + 24 * hour)
    #expect(!history.isOverdue(at: on + 24 * hour))
}

/// Twelve hours before the warning, they are twelve hours before it afterwards too.
@Test(arguments: [1, 900 * 3_600] as [TimeInterval], [-60 * 3_600, nil] as [TimeInterval?])
func onlyTheTimeThatBackupsWereOffDoesNotCount(offFor: TimeInterval, lastBackup: TimeInterval?) {
    var history = CatalogBackupHistory(
        lastBackup: lastBackup.map { now + $0 }, folderChosen: now - (lastBackup == nil ? 12 : 900) * hour)
    history.switchOff(at: now)
    let on = now + offFor
    history.switchOn(at: on)
    #expect(!history.isOverdue(at: on + 11.9 * hour))
    #expect(history.isOverdue(at: on + 12.1 * hour))
}

@Test func switchingOffAndOnEachDayDoesNotPutOffTheWarning() {
    var history = CatalogBackupHistory(lastBackup: now, folderChosen: now - 900 * hour)
    for day in 1...5 {
        let time = now + Double(day) * 23 * hour
        history.switchOff(at: time)
        history.switchOn(at: time + 1)
        #expect(history.isOverdue(at: time + 1) == (day > 3))
    }
}

/// The warning from before it is about a backup that isn't missing any more.
@Test func aBackupThatEndsAfterItsFolderWasSwitchedOffIsNotMissingLater() {
    var history = CatalogBackupHistory(lastBackup: now - 900 * hour)
    history.switchOff(at: now)
    history.add(backupFrom: now, took: 9)
    #expect(history.isOff && history.duration == 9)
    history.switchOn(at: now + 900 * hour)
    #expect(!history.isOverdue(at: now + 923 * hour))
    #expect(history.isOverdue(at: now + 925 * hour))
}
