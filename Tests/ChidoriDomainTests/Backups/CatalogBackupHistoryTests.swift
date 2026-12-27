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
    func isOverdue(switchedOnHoursAgo hours: Double) -> Bool {
        CatalogBackupHistory(lastBackup: now - 900 * hour, folderChosen: now - hours * hour).isOverdue(at: now)
    }
    #expect(!isOverdue(switchedOnHoursAgo: 23))
    #expect(isOverdue(switchedOnHoursAgo: 25))
    #expect(CatalogBackupHistory(lastBackup: now - 900 * hour, folderChosen: now).isDue(at: now))
}
