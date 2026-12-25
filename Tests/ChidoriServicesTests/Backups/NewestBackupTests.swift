// Scenarios: "I restore a backup of a damaged catalog" and "The backups of a damaged catalog
// can't be reached" in features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

@Suite(.timeLimit(.minutes(2)))
struct NewestBackupTests {
    private func name(_ lab: BackupLab, daysAgo days: Double) -> String {
        CatalogBackupName(time: lab.clock.date - days * BackupLab.day, catalogNumber: 1).fileName
    }

    private func addICloudCopy(_ name: String, to lab: BackupLab) throws {
        try FileManager.default.createDirectory(at: lab.iCloudFolder, withIntermediateDirectories: true)
        try Data().write(to: lab.iCloudFolder.appendingPathComponent(name))
    }

    @Test func theNewestInTheBackupFolderIsFound() async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        // Neither is a backup from before now, so none of them is the newest.
        let unfinished = CatalogBackupName(time: lab.clock.date, catalogNumber: 1).unfinishedFileName(id: UUID())
        for other in ["zzz.sqlite", unfinished, name(lab, daysAgo: -30)] {
            try Data().write(to: lab.folder.appendingPathComponent(other))
        }

        #expect(await lab.makeBackups().newestBackup()
            == NewestBackup(path: lab.folder.appendingPathComponent(name(lab, daysAgo: 1)).path))
    }

    /// The Mac's clock was wrong when all of them were made.
    @Test func aBackupFromTheFutureIsBetterThanNone() async throws {
        let lab = try BackupLab()
        let later = name(lab, daysAgo: -30)
        try Data().write(to: lab.folder.appendingPathComponent(later))
        #expect(await lab.makeBackups().newestBackup() == NewestBackup(path: lab.folder.appendingPathComponent(later).path))
    }

    /// Also if copies to iCloud Drive are off by now, because those that are there stay.
    @Test(arguments: [0.5, 3])
    func theNewerOfBothPlacesIsFound(iCloudDaysAgo days: Double) async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        let copy = name(lab, daysAgo: days)
        try addICloudCopy(copy, to: lab)

        let expected = days < 1
            ? lab.iCloudFolder.appendingPathComponent(copy) : lab.folder.appendingPathComponent(name(lab, daysAgo: 1))
        #expect(await lab.makeBackups().newestBackup() == NewestBackup(path: expected.path))
    }

    @Test(arguments: [CatalogBackupError.notConnected, .folderMissing, .noPermission, .tookTooLong], [false, true])
    func aFolderThatCannotBeReachedSaysWhy(problem: CatalogBackupError, hasICloudCopy: Bool) async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        let copy = name(lab, daysAgo: 2)
        if hasICloudCopy {
            try addICloudCopy(copy, to: lab)
        }
        switch problem {
        case .notConnected:
            lab.connection.setMount(nil, of: lab.share)
        case .folderMissing:
            try FileManager.default.moveItem(at: lab.folder, to: lab.url.appendingPathComponent("nas/moved"))
        case .tookTooLong:
            lab.files.intercept { call, _ in if call == .listFiles { throw NASReadError.timedOut } }
        default:
            lab.files.intercept { call, _ in if call == .listFiles { throw problem } }
        }

        #expect(await lab.makeBackups().newestBackup() == NewestBackup(
            path: hasICloudCopy ? lab.iCloudFolder.appendingPathComponent(copy).path : nil, folderProblem: problem))
    }

    /// The same copy usually goes to both places, and iCloud's may have to be downloaded.
    @Test func ofTheSameBackupInBothPlacesTheOneInTheFolderIsFound() async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        try addICloudCopy(name(lab, daysAgo: 1), to: lab)
        #expect(await lab.makeBackups().newestBackup()
            == NewestBackup(path: lab.folder.appendingPathComponent(name(lab, daysAgo: 1)).path))
    }

    /// Restoring the one that was found could lose labels.
    @Test(arguments: [ICloudCopyError.failed, .noPermission, .unavailable], [false, true])
    func aCopyInICloudThatCannotBeSeenIsMentioned(problem: ICloudCopyError, isOn: Bool) async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        try addICloudCopy(name(lab, daysAgo: 0.5), to: lab)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(isOn)
        lab.iCloud.setFailure(problem)

        #expect(await backups.newestBackup() == NewestBackup(
            path: lab.folder.appendingPathComponent(name(lab, daysAgo: 1)).path,
            // Without iCloud Drive and copies in it, there is nothing to miss.
            mayMissICloudCopy: isOn || problem != .unavailable))
    }

    @Test func withoutAnyBackupThereIsNoPath() async throws {
        let empty = try BackupLab()
        #expect(await empty.makeBackups().newestBackup() == NewestBackup(path: nil))
        let withoutFolder = try BackupLab(choosesFolder: false)
        withoutFolder.iCloud.setFailure(.unavailable)
        #expect(await withoutFolder.makeBackups().newestBackup() == NewestBackup(path: nil))
    }

    /// Neither a volume that isn't mounted nor another choice in Settings repairs it.
    @Test func theCatalogStaysDamagedUntilItPassesItsCheck() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        lab.copier.intercept { throw CatalogBackupError.catalogDamaged }
        await backups.backUp()
        #expect(await backups.status().isCatalogDamaged)

        lab.connection.setMount(nil, of: lab.share)
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)
        #expect(await backups.status().isCatalogDamaged)
        try await backups.setFolder(lab.location)
        await backups.setCopiesToICloud(true)
        await backups.setCopiesToICloud(false)
        #expect(await backups.status().isCatalogDamaged)

        lab.connection.setMount(lab.mount, of: lab.share)
        lab.copier.intercept {}
        await backups.backUp()
        #expect(await backups.status().isCatalogDamaged == false)
    }

    /// The last good backup can be so new that none is due.
    @Test(arguments: [false, true])
    func afterALaunchADamagedCatalogIsCheckedAtOnce(isRestored: Bool) async throws {
        let lab = try BackupLab()
        let before = lab.makeBackups()
        await before.backUp()
        lab.copier.intercept { throw CatalogBackupError.catalogDamaged }
        await before.backUp()
        lab.connection.setMount(nil, of: lab.share)

        if isRestored {
            lab.copier.intercept {}
        }
        let backups = lab.makeBackups()
        #expect(await backups.status().isCatalogDamaged == false, "not known yet")
        #expect(await backups.isBackupDue())
        await backups.backUp(onlyWhereDue: true)

        #expect(await backups.status().isCatalogDamaged == !isRestored)
        #expect(await backups.isBackupDue() == false)
        #expect(await lab.makeBackups().isBackupDue() == !isRestored)
    }

    /// Each check copies the whole catalog, and here it can't say whether that is damaged.
    @Test func theCheckAfterALaunchIsMadeOnceAndAddsNoBackup() async throws {
        let lab = try BackupLab()
        await lab.makeBackups().backUp()
        let names = try lab.backupNames()
        lab.settings.saveCatalogWasDamaged(true)

        lab.copier.intercept { throw CatalogBackupError.macFull }
        lab.connection.setMount(nil, of: lab.share)
        let full = lab.makeBackups()
        #expect(await full.isBackupDue())
        await full.backUp(onlyWhereDue: true)
        #expect(await full.isBackupDue() == false)

        lab.copier.intercept(nil)
        lab.connection.setMount(lab.mount, of: lab.share)
        let backups = lab.makeBackups()
        #expect(await backups.isBackupDue(), "the first check said nothing")
        await backups.backUp(onlyWhereDue: true)
        #expect(await backups.isBackupDue() == false)
        #expect(try lab.backupNames() == names)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
        #expect(await lab.makeBackups().isBackupDue() == false)
    }
}
