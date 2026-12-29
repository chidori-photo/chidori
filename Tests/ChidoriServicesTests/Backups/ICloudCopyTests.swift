// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriPersistence
@testable import ChidoriServices

extension BackupLab {
    var iCloudFolder: URL {
        url.appendingPathComponent("icloud/\(SystemICloudCopyStore.folderName)", isDirectory: true)
    }

    func iCloudNames() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: iCloudFolder.path)) ?? [])
    }

    /// What chidori does every few minutes.
    func check(_ backups: CatalogBackups) async {
        if await backups.isBackupDue() {
            await backups.backUp(onlyWhereDue: true)
        }
        await backups.refreshICloudUploads()
    }
}

private extension CatalogBackups {
    /// The status with the newest state of the uploads.
    func newestStatus() async -> CatalogBackupStatus {
        await refreshICloudUploads()
        return status()
    }
}

@Suite(.timeLimit(.minutes(2)))
struct ICloudCopyTests {
    @Test func nothingGoesToICloudUnlessITurnItOn() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()

        #expect(await backups.backUp())

        #expect(lab.iCloudNames().isEmpty)
        #expect(await backups.newestStatus().iCloud == ICloudCopyStatus())
    }

    @Test func bothPlacesGetTheSameBackup() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        #expect(await backups.backUp())

        let name = try #require(try lab.backupNames().first)
        #expect(lab.iCloudNames() == [name])
        let copy = lab.iCloudFolder.appendingPathComponent(name)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: lab.folder.appendingPathComponent(name)))
        #expect(lab.files.count(of: .makeTemporaryFolder) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
        #expect(await backups.newestStatus() == CatalogBackupStatus(
            folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0,
            iCloud: ICloudCopyStatus(
                isOn: true, lastCopy: lab.clock.now, lastCopyDuration: 0, upload: .done, lastUploaded: lab.clock.now
            )
        ))
    }

    @Test func aCopyFromICloudBringsEverythingBack() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        #expect(await backups.backUp())

        let name = try #require(lab.iCloudNames().first)
        try FileManager.default.copyItem(
            at: lab.iCloudFolder.appendingPathComponent(name), to: lab.folder.appendingPathComponent(name)
        )
        #expect(try lab.restore(name) == UserWork(in: lab.catalog))
    }

    /// The NAS comes back after an hour. That must not cost another copy in iCloud.
    @Test func aNASThatIsAwayHoldsNothingUpInICloud() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        await lab.check(backups)
        #expect(await backups.newestStatus().failure == .notConnected)
        #expect(await backups.newestStatus().iCloud.failure == nil)
        #expect(lab.iCloudNames().count == 1)

        for _ in 0..<12 {
            lab.clock.advance(bySeconds: 5 * 60)
            await lab.check(backups)
        }
        lab.connection.setMount(lab.mount, of: lab.share)
        await lab.check(backups)
        #expect(try lab.backupNames().count == 1)
        #expect(lab.iCloudNames().count == 1)
    }

    @Test(arguments: [ICloudCopyError.unavailable, .noPermission, .macFull, .failed])
    func aProblemWithICloudNeverFailsTheBackupOnTheNAS(problem: ICloudCopyError) async throws {
        let lab = try BackupLab()
        lab.iCloud.setFailure(problem)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        #expect(await !backups.backUp())

        #expect(await backups.newestStatus().failure == nil)
        #expect(await backups.newestStatus().iCloud.failure == problem)
        #expect(try lab.backupNames().count == 1)

        // Looking for iCloud Drive costs nothing. After anything else, chidori
        // waits an hour.
        lab.iCloud.setFailure(nil)
        lab.clock.advance(bySeconds: 5 * 60)
        #expect(await backups.isBackupDue() == (problem == .unavailable))
        lab.clock.advance(bySeconds: 60 * 60)
        await lab.check(backups)
        #expect(await backups.newestStatus().iCloud.failure == nil)
        #expect(lab.iCloudNames().count == 1)
        #expect(try lab.backupNames().count == 1)
    }

    @Test func aCatalogThatCannotBeCopiedReachesNeitherPlace() async throws {
        let lab = try BackupLab()
        lab.copier.intercept { throw CatalogBackupError.catalogDamaged }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        #expect(await !backups.backUp())

        #expect(await backups.newestStatus().failure == .catalogDamaged)
        #expect(await backups.newestStatus().iCloud.failure == nil, "said once")
        #expect(lab.iCloudNames().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
        // It is copied once for both places, also when that fails.
        #expect(lab.files.count(of: .makeTemporaryFolder) == 1)

        lab.copier.intercept(nil)
        #expect(await backups.backUp())
    }

    @Test func onlyTheFiveNewestCopiesAreKeptAndMyFilesStay() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.backUp()
        try Data("mine".utf8).write(to: lab.iCloudFolder.appendingPathComponent("notes.txt"))

        // Days pass while chidori stays open.
        for _ in 0..<(7 * 24) {
            lab.clock.advance(bySeconds: 60 * 60)
            await lab.check(backups)
        }

        let copies = lab.iCloudNames().compactMap(CatalogBackupName.init(fileName:))
        #expect(copies.count == 5)
        #expect(copies.map(\.time).max() == lab.clock.now)
        #expect(copies.map(\.time).min() == lab.clock.now - 4 * BackupLab.day)
        #expect(lab.iCloudNames().contains("notes.txt"))
    }

    /// Each day has a new copy on the Mac, but none of them leaves it.
    @Test func copiesThatAreNeverUploadedAreReported() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.backUp()
        let uploaded = lab.clock.now
        #expect(await backups.newestStatus().iCloud.lastUploaded == uploaded)

        lab.iCloud.setUpload(.waiting)
        for _ in 0..<(4 * 24 - 1) {
            lab.clock.advance(bySeconds: 60 * 60)
            await lab.check(backups)
        }
        #expect(await !backups.newestStatus().iCloud.isOverdue)
        lab.clock.advance(bySeconds: 60 * 60)
        await lab.check(backups)

        let status = await backups.newestStatus().iCloud
        #expect(status == ICloudCopyStatus(
            isOn: true, lastCopy: lab.clock.now, lastCopyDuration: 0, upload: .waiting, lastUploaded: uploaded, isOverdue: true
        ))
        // chidori was opened again, and iCloud Drive is off now.
        lab.iCloud.setFailure(.unavailable)
        let reopened = await lab.makeBackups().newestStatus().iCloud
        #expect(reopened.isOverdue)
        #expect(reopened.lastUploaded == uploaded)
        #expect(reopened.failure == .unavailable)
    }

    @Test func aFirstCopyThatIsNotUploadedWithinADayIsReported() async throws {
        let lab = try BackupLab(choosesFolder: false)
        lab.iCloud.setUpload(.iCloudFull)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.backUp()

        #expect(await backups.newestStatus().iCloud.upload == .iCloudFull)
        #expect(await !backups.newestStatus().iCloud.isOverdue)
        lab.clock.advance(bySeconds: BackupLab.day)
        #expect(await backups.newestStatus().iCloud.isOverdue)
    }

    /// Five days of copies that never leave the Mac.
    @Test func theLastUploadedCopyStaysWhileUploadsFail() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        let uploaded = try #require(lab.iCloudNames().first)

        lab.iCloud.setUpload(.failed)
        for _ in 0..<9 {
            lab.clock.advance(bySeconds: BackupLab.day)
            await lab.check(backups)
        }
        #expect(lab.iCloudNames().contains(uploaded))
        #expect(lab.iCloudNames().count == 6)

        lab.iCloud.setUpload(.done)
        await backups.refreshICloudUploads()
        lab.clock.advance(bySeconds: BackupLab.day)
        await lab.check(backups)
        #expect(!lab.iCloudNames().contains(uploaded))
        #expect(lab.iCloudNames().count == 5)
    }

    /// The clock was a year ahead for one copy, and nothing is uploaded since.
    @Test func aCopyFromTheFutureDoesNotTakeThePlaceOfTheLastUploadedOne() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        let uploaded = try #require(lab.iCloudNames().first)
        lab.clock.advance(bySeconds: 365 * BackupLab.day)
        await lab.check(backups)
        lab.clock.jump(bySeconds: -365 * BackupLab.day)

        lab.iCloud.setUpload(.waiting)
        for _ in 0..<6 {
            lab.clock.advance(bySeconds: BackupLab.day)
            await backups.backUp()
        }

        #expect(lab.iCloudNames().contains(uploaded))
    }

    /// Today's copy needs a moment for its upload, like every other.
    @Test func aWeekWithoutChidoriIsNoReasonToWarn() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        lab.clock.advance(bySeconds: 7 * BackupLab.day)
        lab.iCloud.setUpload(.waiting)
        let reopened = lab.makeBackups()

        await reopened.backUp(onlyWhereDue: true)

        #expect(await !reopened.newestStatus().iCloud.isOverdue)
    }

    @Test func aStalledICloudDriveHoldsUpNothingAboutTheNAS() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.iCloud.setBeforeListing { try gate.block() }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        let running = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)

        #expect(try lab.backupNames().count == 1)
        #expect(await backups.status().lastBackup == lab.clock.now)
        gate.open()
        #expect(await running.value)
    }

    @Test func turningItOffWhileAskingAboutUploadsKeepsItOff() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.backUp()
        let gate = StalledReads()
        defer { gate.open() }
        lab.iCloud.setBeforeListing { try gate.block() }

        let asking = Task { await backups.refreshICloudUploads() }
        try await gate.waitForBlocked(1)
        await backups.setCopiesToICloud(false)
        gate.open()
        await asking.value

        #expect(!lab.settings.loadICloudCopies().isOn)
    }

    /// The upload from before says nothing about whether uploads work now, and doesn't make the
    /// new copy a backup.
    @Test func afterTurningItOnAgainANewCopyHasOneDayForItsUpload() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        let earlier = lab.clock.now
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        await backups.setCopiesToICloud(false)
        lab.clock.advance(bySeconds: 90 * BackupLab.day)
        lab.iCloud.setUpload(.waiting)

        await backups.setCopiesToICloud(true)
        await lab.check(backups)

        #expect(await backups.status().iCloud == ICloudCopyStatus(
            isOn: true, lastCopy: lab.clock.now, lastCopyDuration: 0, upload: .waiting, lastUploaded: earlier
        ))
        lab.clock.advance(bySeconds: BackupLab.day - 1)
        await lab.check(backups)
        #expect(await !backups.status().iCloud.isOverdue)
        lab.clock.advance(bySeconds: 1)
        await lab.check(backups)
        #expect(await backups.status().iCloud.isOverdue)
    }

    @Test func aClockSetBackDoesNotHideThatUploadsAreMissing() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        lab.clock.advance(bySeconds: 400 * BackupLab.day)
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        lab.clock.jump(bySeconds: -400 * BackupLab.day)
        lab.iCloud.setUpload(.waiting)
        await backups.setCopiesToICloud(false)
        await backups.setCopiesToICloud(true)

        await lab.check(backups)

        #expect(await backups.status().iCloud.lastUploaded == nil)
        #expect(await backups.status().iCloud.upload == .waiting)
    }

    @Test func aCopyIRemovedIsNotCalledUploaded() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        lab.clock.advance(bySeconds: BackupLab.day)
        await lab.check(backups)
        let newest = try #require(lab.iCloudNames().max())

        try FileManager.default.removeItem(at: lab.iCloudFolder.appendingPathComponent(newest))
        await backups.refreshICloudUploads()

        #expect(await backups.status().iCloud.upload == nil)
    }

    @Test func aFullMacIsReportedAsSuch() async throws {
        let lab = try BackupLab(choosesFolder: false)
        lab.copier.intercept { throw CatalogBackupError.macFull }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        await backups.backUp()

        #expect(await backups.status().iCloud.failure == .macFull)
    }

    /// Each attempt copies the whole catalog.
    @Test func aCopyForICloudDoesNotRetryAFullNASTooSoon() async throws {
        let lab = try BackupLab()
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        let backups = lab.makeBackups()
        await backups.backUp()
        let attempts = lab.files.count(of: .write)

        await backups.setCopiesToICloud(true)
        await lab.check(backups)

        #expect(lab.iCloudNames().count == 1)
        #expect(lab.files.count(of: .write) == attempts)
    }

    @Test func turningItOffKeepsTheCopiesAndMakesNoMore() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.backUp()
        let time = lab.clock.now

        await backups.setCopiesToICloud(false)
        lab.clock.advance(bySeconds: 9 * BackupLab.day)

        #expect(await !backups.isBackupDue())
        #expect(await !backups.backUp())
        #expect(await backups.newestStatus() == CatalogBackupStatus(
            folder: nil, iCloud: ICloudCopyStatus(lastCopy: time, lastCopyDuration: 0)))
        #expect(lab.iCloudNames().count == 1)

        await backups.setCopiesToICloud(true)
        #expect(await backups.isBackupDue())
    }

    @Test func aCopyThatWasRunningDoesNotTurnItOnAgain() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let gate = StalledReads()
        defer { gate.open() }
        lab.iCloud.setBeforeAdding { try gate.block() }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        let running = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        await backups.setCopiesToICloud(false)
        gate.open()

        #expect(await !running.value)
        #expect(await backups.status().iCloud == ICloudCopyStatus(lastCopy: lab.clock.now, lastCopyDuration: 0),
                "it is there all the same")
        #expect(lab.iCloudNames().count == 1)
    }
}
