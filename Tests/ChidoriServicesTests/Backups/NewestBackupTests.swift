// Scenarios: "I restore a backup of a damaged catalog" and "The backups of a damaged catalog
// can't be reached" in features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

@Suite(.timeLimit(.minutes(2)))
struct NewestBackupTests {
    private func name(_ lab: BackupLab, daysAgo days: Double) -> String {
        CatalogBackupName(time: lab.clock.now - days * BackupLab.day, catalogNumber: 1).fileName
    }

    private func addICloudCopy(_ name: String, to lab: BackupLab) throws {
        try FileManager.default.createDirectory(at: lab.iCloudFolder, withIntermediateDirectories: true)
        try Data().write(to: lab.iCloudFolder.appendingPathComponent(name))
    }

    @Test func theNewestInTheBackupFolderIsFound() async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        // Neither is a backup from before now, so none of them is the newest.
        let unfinished = CatalogBackupName(time: lab.clock.now, catalogNumber: 1).unfinishedFileName(id: UUID())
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

    /// Nobody waits for the answer anymore, so it names no other problem than before.
    @Test func whoStopsLookingForTheVolumeIsNotToldThatTheFolderIsBroken() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.connection.setBeforeMountLookup { try? gate.block() }
        let backups = lab.makeBackups()
        let search = Task { await backups.newestBackup() }
        try await gate.waitForBlocked(1)
        search.cancel()
        #expect(await search.value.folderProblem == .notConnected)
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

    /// Before any new check. A restored catalog is another one, so that is about the one before.
    @Test(arguments: [false, true])
    func afterALaunchOnlyTheSameCatalogIsStillDamaged(isRestored: Bool) async throws {
        let lab = try BackupLab()
        lab.copier.intercept { throw CatalogBackupError.catalogDamaged }
        await lab.makeBackups().backUp()
        lab.copier.intercept(nil)

        if isRestored {
            lab.copier.restoreBackup()
        }
        let backups = lab.makeBackups()
        #expect(await backups.status().isCatalogDamaged == !isRestored)
        #expect(await backups.status().failure == nil)
    }

    /// The check after a launch is short and misses this damage, so it mustn't take back what the
    /// longer check of a copy found.
    @Test(arguments: HiddenDamage.allCases)
    func damageThatOnlyTheCheckOfACopyFindsIsKnownUntilItIsRepaired(damage: HiddenDamage) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let path = lab.url.appendingPathComponent("catalog/catalog.sqlite").path
        try damage.happen(toCatalogAt: path)

        let backups = lab.makeBackups()
        #expect(await !backups.backUp())
        #expect(await backups.status().isCatalogDamaged)
        #expect(await backups.status().failure == .catalogDamaged)
        #expect(try lab.fileNames() == earlier)

        let reopened = lab.makeBackups()
        await reopened.checkCatalog()
        #expect(await reopened.status().isCatalogDamaged)

        try damage.repair(catalogAt: path)
        let repaired = lab.makeBackups()
        await repaired.checkCatalog()
        #expect(await !repaired.status().isCatalogDamaged)
        #expect(await repaired.backUp())
    }

    @Test func damageThatAChangeFindsIsKnownAtOnceAndAfterALaunch() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        #expect(await !backups.status().isCatalogDamaged)
        await backups.noteDamage()
        #expect(await backups.status().isCatalogDamaged)
        #expect(await lab.makeBackups().status().isCatalogDamaged)
        #expect(lab.files.count(of: .makeTemporaryFolder) == 0, "nothing was checked or copied")
    }

    /// It looked at the catalog before, and may have missed what the change found.
    @Test(arguments: ["the check after a launch", "a backup"])
    func aCheckThatWasRunningDoesNotTakeThatBack(check: String) async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.copier.interceptCheck { try gate.block() }
        lab.copier.intercept { try gate.block() }
        let backups = lab.makeBackups()
        let running = Task {
            if check == "a backup" { await backups.backUp() } else { await backups.checkCatalog() }
        }
        try await gate.waitForBlocked(1)
        await backups.noteDamage()
        gate.open()
        _ = await running.value
        #expect(await backups.status().isCatalogDamaged)

        // One that begins afterwards does.
        await backups.checkCatalog()
        #expect(await !backups.status().isCatalogDamaged)
    }

    /// It finds damage in a catalog that was fine, and the other way around.
    @Test func theCheckAfterALaunchDecidesUntilTheNextOne() async throws {
        let lab = try BackupLab()
        lab.copier.interceptCheck { throw CatalogBackupError.catalogDamaged }
        let damaged = lab.makeBackups()
        #expect(await !damaged.status().isCatalogDamaged)
        await damaged.checkCatalog()
        #expect(await damaged.status().isCatalogDamaged)

        lab.copier.interceptCheck { throw CatalogBackupError.catalogNotCopied }
        let unknown = lab.makeBackups()
        await unknown.checkCatalog()
        #expect(await unknown.status().isCatalogDamaged, "that check said nothing")

        lab.copier.interceptCheck(nil)
        let fine = lab.makeBackups()
        await fine.checkCatalog()
        #expect(await !fine.status().isCatalogDamaged)
        #expect(await !lab.makeBackups().status().isCatalogDamaged)
        #expect(lab.files.count(of: .makeTemporaryFolder) == 0, "it needs no copy")
        #expect(try lab.backupNames().isEmpty)
    }
}
