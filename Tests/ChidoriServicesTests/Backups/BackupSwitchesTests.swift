// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

/// Which places are switched on.
struct PlacesOn: Sendable, CustomTestStringConvertible {
    let folder: Bool
    let iCloud: Bool
    var testDescription: String { "folder \(folder ? "on" : "off"), iCloud Drive \(iCloud ? "on" : "off")" }

    static let all = [(true, true), (true, false), (false, true), (false, false)].map(PlacesOn.init)
}

private extension BackupLab {
    /// Both places have a backup from now, and then only these are left on.
    func makeBackups(on places: PlacesOn) async -> CatalogBackups {
        let backups = makeBackups()
        await backups.setCopiesToICloud(true)
        #expect(await backups.backUp())
        await backups.refreshICloudUploads()
        await backups.setBacksUpToFolder(places.folder)
        await backups.setCopiesToICloud(places.iCloud)
        return backups
    }
}

@Suite(.timeLimit(.minutes(2)))
struct BackupSwitchesTests {
    @Test(arguments: PlacesOn.all)
    func onlyPlacesThatAreOnGetBackupsAndCanBeOverdue(places: PlacesOn) async throws {
        let lab = try BackupLab()
        let first = lab.clock.now
        let backups = await lab.makeBackups(on: places)
        #expect(await !backups.isBackupDue())
        lab.clock.advance(bySeconds: 4 * BackupLab.day)

        let isAnyOn = places.folder || places.iCloud
        var status = await backups.status()
        #expect(status.isFolderOn == places.folder && status.iCloud.isOn == places.iCloud)
        #expect(status.isOverdue == places.folder)
        #expect(status.iCloud.isOverdue == places.iCloud)
        #expect(await backups.isBackupDue() == isAnyOn)

        #expect(await backups.backUp(onlyWhereDue: true) == isAnyOn)
        #expect(try lab.backupNames().count == (places.folder ? 2 : 1))
        #expect(lab.iCloudNames().count == (places.iCloud ? 2 : 1))
        // What is off is remembered.
        status = await backups.status()
        #expect(status.folder == lab.location)
        #expect(status.lastBackup == (places.folder ? lab.clock.now : first))
        #expect(status.iCloud.lastCopy == (places.iCloud ? lab.clock.now : first))
        #expect(!status.isOverdue && !status.iCloud.isOverdue)

        // Back Up Now does the same, also after chidori was opened again.
        #expect(await lab.makeBackups().backUp() == isAnyOn)
        #expect(try lab.backupNames().count == (places.folder ? 3 : 1))
        #expect(lab.iCloudNames().count == (places.iCloud ? 3 : 1))
    }

    @Test func aPlaceThatIsSwitchedOnAgainIsDueOnceItsLastBackupIsADayOld() async throws {
        let lab = try BackupLab()
        let backups = await lab.makeBackups(on: PlacesOn(folder: false, iCloud: false))
        let first = lab.clock.now
        lab.clock.advance(bySeconds: BackupLab.day / 2)

        await backups.setBacksUpToFolder(true)
        await backups.setCopiesToICloud(true)
        #expect(await !backups.isBackupDue())
        #expect(await backups.status().lastBackup == first)
        #expect(await backups.status().iCloud.lastCopy == first)
        lab.clock.advance(bySeconds: BackupLab.day / 2)
        #expect(await backups.isBackupDue())
        await backups.setBacksUpToFolder(false)
        #expect(await backups.isBackupDue(), "iCloud Drive")
        await backups.setCopiesToICloud(false)
        #expect(await !backups.isBackupDue())
        lab.clock.advance(bySeconds: 30 * BackupLab.day)
        await backups.setBacksUpToFolder(true)
        #expect(await backups.isBackupDue())
        #expect(await !backups.status().isOverdue, "there was none to miss")
    }

    /// Also if chidori was opened again while they were off.
    @Test(arguments: [0, 1, 30 * BackupLab.day])
    func switchingAPlaceOffAndOnHidesNoOverdueBackup(offFor: TimeInterval) async throws {
        let lab = try BackupLab()
        let before = await lab.makeBackups(on: PlacesOn(folder: true, iCloud: true))
        lab.connection.setMount(nil, of: lab.share)
        lab.iCloud.setFailure(.noPermission)
        lab.clock.advance(bySeconds: 4 * BackupLab.day)
        await lab.check(before)
        #expect(await before.status().isOverdue)
        #expect(await before.status().iCloud.isOverdue)

        await before.setBacksUpToFolder(false)
        await before.setCopiesToICloud(false)
        #expect(await !before.status().isOverdue)
        #expect(await !before.status().iCloud.isOverdue)
        lab.clock.advance(bySeconds: offFor)
        let backups = lab.makeBackups()
        await backups.setBacksUpToFolder(true)
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        #expect(await backups.status().isOverdue)
        #expect(await backups.status().iCloud.isOverdue)
    }

    @Test(arguments: [false, true])
    func aBackupThatIsRunningWhenItsFolderIsSwitchedOffEndsCleanly(fails: Bool) async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, _ in
            guard call == .rename else { return }
            try gate.block()
            if fails { throw CatalogBackupError.nasFull }
        }
        let backups = lab.makeBackups()
        let time = lab.clock.now

        let running = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        await backups.setBacksUpToFolder(false)
        gate.open()

        #expect(await !running.value, "the folder isn't on any more")
        #expect(try lab.fileNames().count == (fails ? 0 : 1))
        #expect(try lab.fileNames() == lab.backupNames(), "nothing unfinished")
        #expect(await backups.status() == CatalogBackupStatus(
            folder: lab.location, isFolderOff: true, lastBackup: fails ? nil : time,
            lastBackupDuration: fails ? nil : 0))
        await backups.setBacksUpToFolder(true)
        #expect(await backups.isBackupDue() == fails)
    }

    @Test func iCloudDriveSwitchedOffDuringTheBackupOnTheNASGetsNoCopy() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, _ in if call == .rename { try gate.block() } }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        let running = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        await backups.setCopiesToICloud(false)
        gate.open()

        #expect(await !running.value)
        #expect(try lab.backupNames().count == 1)
        #expect(lab.iCloudNames().isEmpty)
    }

    @Test func switchingTheFolderOffForgetsWhyItFailed() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let backups = lab.makeBackups()
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)
        await backups.setBacksUpToFolder(false)
        #expect(await backups.status().failure == nil)
    }

    /// Whoever chooses a folder wants backups there.
    @Test func choosingAFolderSwitchesItOn() async throws {
        let lab = try BackupLab()
        let backups = await lab.makeBackups(on: PlacesOn(folder: false, iCloud: false))
        try await backups.setFolder(lab.location)
        #expect(await backups.status().isFolderOn)
        #expect(await !backups.isBackupDue(), "it is the same folder, with its backup")

        await backups.setBacksUpToFolder(false)
        try await backups.setFolder(lab.makeFolder("another"))
        #expect(await backups.status().isFolderOn)
        #expect(await backups.isBackupDue())
    }

    @Test func withoutAFolderThereIsNothingToSwitchOn() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        for isOn in [true, false] {
            await backups.setBacksUpToFolder(isOn)
            #expect(await backups.status() == CatalogBackupStatus(folder: nil))
        }
        #expect(await !backups.isBackupDue())
    }

    @Test func theNewestBackupIsFoundInPlacesThatAreOff() async throws {
        let lab = try BackupLab()
        let backups = await lab.makeBackups(on: PlacesOn(folder: false, iCloud: false))
        let name = try #require(lab.backupNames().first)
        #expect(await backups.newestBackup() == NewestBackup(path: lab.folder.appendingPathComponent(name).path))

        try FileManager.default.removeItem(at: lab.folder.appendingPathComponent(name))
        #expect(await backups.newestBackup() == NewestBackup(path: lab.iCloud.path(of: name)))
        lab.connection.setMount(nil, of: lab.share)
        lab.iCloud.setFailure(.unavailable)
        #expect(await backups.newestBackup() == NewestBackup(
            path: nil, folderProblem: .notConnected, mayMissICloudCopy: true))
    }

    /// Why the catalog can't be used, and how a lab gets there and back.
    enum CatalogTrouble: CaseIterable {
        case isUnreadable, cannotBeCopied

        fileprivate func begin(in lab: BackupLab) throws {
            switch self {
            case .isUnreadable: try lab.breakRootFolder()
            case .cannotBeCopied: lab.copier.intercept { throw CatalogBackupError.catalogNotCopied }
            }
        }

        fileprivate func end(in lab: BackupLab) throws {
            switch self {
            case .isUnreadable: try lab.breakRootFolder(false)
            case .cannotBeCopied: lab.copier.intercept(nil)
            }
        }
    }

    /// It is about no place. So one that is on says it, also right after the other was switched
    /// off, and never both.
    @Test(arguments: CatalogTrouble.allCases, PlacesOn.all)
    func aCatalogThatCannotBeUsedIsSaidOnceAndAtOnceWhateverIsSwitched(trouble: CatalogTrouble, first: PlacesOn) async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setBacksUpToFolder(first.folder)
        await backups.setCopiesToICloud(first.iCloud)
        try trouble.begin(in: lab)
        #expect(await !backups.backUp())
        let isKnown = first.folder || first.iCloud
        for places in [first] + PlacesOn.all + PlacesOn.all.reversed() + [first] {
            await backups.setBacksUpToFolder(places.folder)
            await backups.setCopiesToICloud(places.iCloud)
            let status = await backups.status()
            #expect(status.failure == (isKnown && places.folder ? .catalogNotCopied : nil), "\(places)")
            #expect(status.iCloud.failure
                == (isKnown && places.iCloud && !places.folder ? .catalog(.catalogNotCopied) : nil), "\(places)")
        }
    }

    /// The places have today's backup, so only looking at the catalog can tell.
    @Test func aCatalogThatCanBeReadAgainIsNoLongerReported() async throws {
        let lab = try BackupLab()
        let backups = await lab.makeBackups(on: PlacesOn(folder: true, iCloud: true))
        try CatalogTrouble.isUnreadable.begin(in: lab)
        #expect(await !backups.isBackupDue())
        #expect(await backups.status().failure == .catalogNotCopied)
        try CatalogTrouble.isUnreadable.end(in: lab)
        #expect(await !backups.isBackupDue())
        #expect(await backups.status().failure == nil)
    }

    /// Each attempt copies the whole catalog. That it can be read says nothing about that.
    @Test func aCatalogThatCannotBeCopiedIsTriedAgainAfterAnHourOrWhenAPlaceIsSwitchedOn() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        try CatalogTrouble.cannotBeCopied.begin(in: lab)
        await lab.check(backups)
        lab.clock.advance(bySeconds: 59 * 60)
        #expect(await !backups.isBackupDue())
        #expect(await backups.status().failure == .catalogNotCopied)

        await backups.setCopiesToICloud(false)
        #expect(await !backups.isBackupDue())
        await backups.setCopiesToICloud(true)
        #expect(await backups.isBackupDue())
        await lab.check(backups)
        #expect(await !backups.isBackupDue())

        lab.clock.advance(bySeconds: 60 * 60)
        try CatalogTrouble.cannotBeCopied.end(in: lab)
        await lab.check(backups)
        #expect(await backups.status().failure == nil)
        #expect(await backups.status().iCloud.failure == nil)
        #expect(try lab.backupNames().count == 1)
        #expect(lab.iCloudNames().count == 1)
    }

    /// The places have today's backup, so nothing copies the catalog again until tomorrow.
    @Test func aCatalogThatCanBeReadButNotCopiedIsStillReported() async throws {
        let lab = try BackupLab()
        let backups = await lab.makeBackups(on: PlacesOn(folder: true, iCloud: true))
        try CatalogTrouble.cannotBeCopied.begin(in: lab)
        #expect(await !backups.backUp())
        lab.clock.advance(bySeconds: 2 * 60 * 60)
        #expect(await !backups.isBackupDue())
        #expect(await backups.status().failure == .catalogNotCopied)
    }

    /// The backup in the folder ends before anything is copied.
    @Test func aCatalogThatCannotBeCopiedIsSaidBesideAFolderThatIsAway() async throws {
        let lab = try BackupLab()
        lab.connection.setMount(nil, of: lab.share)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        try CatalogTrouble.cannotBeCopied.begin(in: lab)
        #expect(await !backups.backUp())
        #expect(await backups.status().failure == .notConnected)
        #expect(await backups.status().iCloud.failure == .catalog(.catalogNotCopied))
    }

    /// The place has a problem of its own, and before or after that the catalog has one.
    @Test(arguments: CatalogTrouble.allCases, [true, false])
    func onlyTheNewestReasonIsSaidAboutAPlace(trouble: CatalogTrouble, isFolder: Bool) async throws {
        let lab = try BackupLab(choosesFolder: isFolder)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(!isFolder)
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        lab.iCloud.setBeforeAdding { throw ICloudCopyError.failed }
        func expect(ownReason: Bool, _ comment: Comment) async {
            #expect(await !backups.backUp())
            let status = await backups.status()
            #expect(status.failure == (isFolder ? ownReason ? .nasFull : .catalogNotCopied : nil), comment)
            #expect(status.iCloud.failure == (isFolder ? nil : ownReason ? .failed : .catalog(.catalogNotCopied)), comment)
        }
        await expect(ownReason: true, "before")
        try trouble.begin(in: lab)
        await expect(ownReason: false, "during")
        try trouble.end(in: lab)
        await expect(ownReason: true, "after")
    }

    @Test func iCloudDriveThatIsOffIsSaidAfterACatalogThatCouldNotBeCopied() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        try CatalogTrouble.cannotBeCopied.begin(in: lab)
        await backups.backUp()
        #expect(await backups.status().iCloud.failure == .catalog(.catalogNotCopied))
        // The next backup ends before anything is copied.
        lab.iCloud.setFailure(.unavailable)
        await backups.backUp()
        #expect(await backups.status().iCloud.failure == .unavailable)
    }

    /// The copy on the Mac takes 5 seconds, sending it 200, and the one in iCloud Drive 2.
    @Test(arguments: PlacesOn.all.prefix(3))
    func howLongEachPlaceTookIsRemembered(places: PlacesOn) async throws {
        let lab = try BackupLab()
        let clock = lab.clock
        lab.copier.intercept { clock.advance(bySeconds: 5) }
        lab.files.intercept { call, _ in if call == .rename { clock.advance(bySeconds: 200) } }
        lab.iCloud.setBeforeAdding { clock.advance(bySeconds: 2) }
        let backups = lab.makeBackups()
        await backups.setBacksUpToFolder(places.folder)
        await backups.setCopiesToICloud(places.iCloud)
        #expect(await backups.backUp())

        // Also after chidori was opened again.
        let status = await lab.makeBackups().status()
        #expect(status.lastBackupDuration == (places.folder ? 205 : nil))
        #expect(status.iCloud.lastCopyDuration == (places.iCloud ? 7 : nil), "with or without the NAS before")
    }

    /// The user or macOS can set the clock, and the Mac can sleep.
    @Test(arguments: [3_600, -3_600, -3] as [TimeInterval])
    func aClockThatJumpsDuringABackupDoesNotChangeHowLongItTook(seconds: TimeInterval) async throws {
        let lab = try BackupLab()
        let clock = lab.clock
        lab.copier.intercept {
            clock.advance(bySeconds: 5)
            clock.jump(bySeconds: seconds)
        }
        lab.iCloud.setBeforeAdding {
            clock.advance(bySeconds: 2)
            clock.jump(bySeconds: seconds)
        }
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        #expect(await backups.backUp())
        #expect(await backups.status().lastBackupDuration == 5)
        #expect(await backups.status().iCloud.lastCopyDuration == 7)
    }
}
