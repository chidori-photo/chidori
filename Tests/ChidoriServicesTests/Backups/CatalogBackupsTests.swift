// Covers features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriPersistence
@testable import ChidoriServices

/// Something that goes wrong during a backup.
struct BackupFault: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let reason: CatalogBackupError
    /// Starts to interfere.
    let begin: @Sendable (BackupLab) -> Void
}

/// Changes the unfinished copy on the NAS right before it is read back.
private func beforeReadingBack(
    in lab: BackupLab, _ change: @escaping @Sendable (FileHandle) throws -> Void
) {
    lab.files.intercept { [folder = lab.folder] call, count in
        guard call == .read, count == 1 else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where CatalogBackupName.isUnfinished(fileName: name) {
            let file = try FileHandle(forUpdating: folder.appendingPathComponent(name))
            try change(file)
            try file.close()
        }
    }
}

/// Changes the copy on the Mac right before the first call of this kind.
private func changeTemporaryFile(
    in lab: BackupLab, before changed: BackupCall, _ change: @escaping @Sendable (FileHandle) throws -> Void
) {
    lab.files.intercept { [directory = lab.temporaryDirectory] call, count in
        guard call == changed, count == 1 else { return }
        for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let file = try FileHandle(forUpdating: folder.appendingPathComponent("catalog.sqlite"))
            try change(file)
            try file.close()
        }
    }
}

private func fail(_ call: BackupCall, number: Int = 1, with error: CatalogBackupError) -> @Sendable (BackupLab) -> Void {
    { $0.files.intercept { if $0 == call, $1 == number { throw error } } }
}

private let faults: [BackupFault] = [
    BackupFault(testDescription: "no volume", reason: .notConnected) { $0.connection.setMount(nil, of: $0.share) },
    BackupFault(testDescription: "only the volume's folder is left", reason: .notConnected) {
        $0.files.disconnect()
    },
    BackupFault(testDescription: "volume gone in the middle", reason: .notConnected) { lab in
        lab.files.intercept { [files = lab.files] call, count in
            if call == .write, count == 2 { files.disconnect() }
        }
    },
    BackupFault(testDescription: "volume gone while reading back", reason: .notConnected) { lab in
        lab.files.intercept { [files = lab.files] call, count in
            if call == .read, count == 2 { files.disconnect() }
        }
    },
    BackupFault(testDescription: "an outage that looks like missing permission", reason: .notConnected) { lab in
        lab.files.intercept { [connection = lab.connection] call, count in
            if call == .write, count == 2 {
                connection.setReadResult(.failed)
                throw CatalogBackupError.noPermission
            }
        }
    },
    BackupFault(testDescription: "no permission", reason: .noPermission, begin: fail(.listFiles, with: .noPermission)),
    BackupFault(testDescription: "NAS full", reason: .nasFull, begin: fail(.write, number: 3, with: .nasFull)),
    BackupFault(testDescription: "no room for a folder on the Mac", reason: .macFull, begin: fail(.makeTemporaryFolder, with: .macFull)),
    BackupFault(testDescription: "Mac full", reason: .macFull) {
        $0.copier.intercept { throw CatalogBackupError.macFull }
    },
    BackupFault(testDescription: "damaged catalog", reason: .catalogDamaged) {
        $0.copier.intercept { throw CatalogBackupError.catalogDamaged }
    },
    BackupFault(testDescription: "temporary copy gone", reason: .catalogNotCopied, begin: fail(.readTemporaryFile, number: 2, with: .catalogNotCopied)),
    // Not where a part ends, and long before the end of the file.
    BackupFault(testDescription: "temporary copy ends early", reason: .catalogNotCopied) {
        $0.files.endFiles(at: 70_000, for: [.readTemporaryFile])
    },
    BackupFault(testDescription: "temporary copy and the one on the NAS end early at the same place", reason: .catalogNotCopied) {
        $0.files.endFiles(at: 70_000)
    },
    BackupFault(testDescription: "temporary copy has more than its size", reason: .catalogNotCopied) { lab in
        changeTemporaryFile(in: lab, before: .readTemporaryFile) {
            try $0.seekToEnd()
            try $0.write(contentsOf: Data(repeating: 1, count: 100))
        }
    },
    BackupFault(testDescription: "temporary copy is empty", reason: .catalogNotCopied) { lab in
        changeTemporaryFile(in: lab, before: .temporaryFileSize) { try $0.truncate(atOffset: 0) }
    },
    BackupFault(testDescription: "NAS returns less than it has", reason: .copyDamaged) {
        $0.files.endFiles(at: 70_000, for: [.read])
    },
    BackupFault(testDescription: "copy cut short", reason: .copyDamaged) { lab in
        beforeReadingBack(in: lab) { try $0.truncate(atOffset: 64 * 1_024) }
    },
    BackupFault(testDescription: "one wrong byte", reason: .copyDamaged) { lab in
        beforeReadingBack(in: lab) {
            try $0.seek(toOffset: 70_000)
            let byte = try #require(try $0.read(upToCount: 1)?.first)
            try $0.seek(toOffset: 70_000)
            try $0.write(contentsOf: [~byte])
        }
    },
    BackupFault(testDescription: "renaming fails", reason: .nasFailed, begin: fail(.rename, with: .nasFailed)),
]

@Suite(.timeLimit(.minutes(2)))
struct CatalogBackupsTests {
    @Test func aBackupHoldsEverythingIAdded() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0))
        let name = CatalogBackupName(time: lab.clock.now, catalogNumber: CatalogDatabase.catalogNumber, annotationCount: 31)
        #expect(try lab.fileNames() == [name.fileName])
        let work = try UserWork(in: lab.catalog)
        #expect(work.itemLabels.count == 30 && work.missing.count == 10 && work.job == .queued)
        #expect(try lab.restore(name.fileName) == work)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
    }

    @Test func labelingGoesOnDuringABackup() async throws {
        let lab = try BackupLab()
        let catalog = lab.catalog
        let ids = try catalog.mediaItems(inFolder: 1).map(\.id)
        // Labels a photo at every step of the backup.
        lab.files.intercept { call, count in
            _ = try catalog.setMediaItemColorLabels(ids: ids, label: count.isMultiple(of: 2) ? .green : .yellow)
        }
        let backups = lab.makeBackups()
        await backups.backUp()

        #expect(await backups.status().failure == nil)
        let restored = try lab.restore(try #require(try lab.backupNames().first))
        #expect(Set(restored.itemLabels.values).count == 1)
        #expect(restored.itemLabels.count == 200)
    }

    @Test(arguments: faults)
    func afterAFailureEarlierBackupsAreUnchangedAndTheNextOneWorks(fault: BackupFault) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        fault.begin(lab)
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == fault.reason)
        #expect(await backups.status().lastBackup == nil)
        #expect(try lab.backupNames() == earlier)
        #expect(try earlier.allSatisfy(lab.isUnchanged))
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
        if fault.reason != .notConnected {
            #expect(try lab.fileNames() == earlier)
        }

        lab.files.intercept(nil)
        lab.files.disconnect(false)
        lab.files.endFiles(at: nil)
        lab.copier.intercept(nil)
        lab.connection.setMount(lab.mount, of: lab.share)
        lab.connection.setReadResult(.succeeded)
        await backups.backUp()

        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0))
        #expect(try lab.fileNames().count == 5)
        #expect(try lab.backupNames().count == 5)
        try lab.requireNoHarm(to: earlier, "\(fault.testDescription)")
    }

    /// Both places get the same file. If it isn't what it was, neither may have it, and one message says so.
    @Test(arguments: faults.filter { $0.testDescription.hasPrefix("temporary copy") })
    func iCloudDriveGetsNoFileThatIsWrongOnThisMac(fault: BackupFault) async throws {
        let lab = try BackupLab()
        fault.begin(lab)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)

        #expect(await !backups.backUp())

        #expect(lab.iCloudNames().isEmpty)
        let status = await backups.status()
        #expect(status.failure == fault.reason)
        #expect(status.iCloud.failure == nil)
    }

    enum NASBefore: CaseIterable { case isOff, failed, hasItsBackup }
    enum FileOnMac: CaseIterable { case endsEarly, isLonger, isGone }

    /// The file is wrong only after the NAS had its turn, so nobody but the copy for iCloud Drive can notice.
    @Test(arguments: NASBefore.allCases, FileOnMac.allCases)
    func iCloudDriveRefusesAFileThatIsNotWhatWasChecked(nas: NASBefore, file: FileOnMac) async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await backups.setBacksUpToFolder(nas != .isOff)
        lab.files.intercept { [directory = lab.temporaryDirectory] call, count in
            if nas == .failed, call == .write { throw CatalogBackupError.nasFull }
            guard call == .temporaryFileSize, count == 2 else { return }
            for folder in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                let copy = folder.appendingPathComponent("catalog.sqlite")
                if file == .isGone {
                    try FileManager.default.removeItem(at: copy)
                    continue
                }
                let handle = try FileHandle(forUpdating: copy)
                let end = try handle.seekToEnd()
                try handle.truncate(atOffset: file == .endsEarly ? end - 4_096 : end + 4_096)
                try handle.close()
            }
        }

        #expect(await !backups.backUp())

        #expect(lab.iCloudNames().isEmpty)
        let status = await backups.status()
        #expect(status.failure == (nas == .failed ? .nasFull : nil), "it isn't said of the NAS")
        #expect(status.iCloud.failure == .catalog(.catalogNotCopied))
        #expect(try lab.backupNames().count == (nas == .hasItsBackup ? 1 : 0))

        lab.files.intercept(nil)
        #expect(await backups.backUp())
        #expect(lab.iCloudNames().count == 1)
    }

    /// Quitting ends every step at once, so nothing after it happens, not even
    /// tidying up.
    @Test func quittingAtAnyMomentDoesNoHarm() async throws {
        // Two or three parts have every kind of step: each more repeats the same ones.
        let partSize = 96 * 1_024
        let whole = try BackupLab()
        _ = try whole.addEarlierBackups()
        let steps = Counter()
        whole.files.intercept { _, _ in steps.increment() }
        await whole.makeBackups(partSize: partSize).backUp()
        try #require(steps.value > 10)
        try #require((2...3).contains(whole.files.count(of: .write)))

        for last in 0..<steps.value {
            let lab = try BackupLab()
            let earlier = try lab.addEarlierBackups()
            let done = Counter()
            lab.files.intercept { _, _ in
                if done.increment() > last { throw CatalogBackupError.notConnected }
            }
            await lab.makeBackups(partSize: partSize).backUp()
            try lab.requireNoHarm(to: earlier, "quit after step \(last)")

            lab.files.intercept(nil)
            lab.clock.advance(bySeconds: BackupLab.day)
            let reopened = lab.makeBackups(partSize: partSize)
            await reopened.backUp()

            #expect(await reopened.status().failure == nil)
            try lab.requireNoHarm(to: earlier, "backup after quitting after step \(last)")
            #expect(try lab.fileNames().count == 5, "nothing unfinished is left after step \(last)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
        }
    }

    /// The blocked call can still go through later, even after the next backup.
    @Test(arguments: [BackupCall.listFiles, .write, .read, .rename])
    func aStuckCallEndsTheBackupAndDoesNoHarmLater(stuck: BackupCall) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { if $0 == stuck, $1 == 1 { try gate.block() } }
        let timeLimit = ManualTimeLimit()
        let backups = lab.makeBackups(reader: NASReader(
            maxReads: 1, maxThreads: 4, afterTimeLimit: { timeLimit.schedule($0) }
        ))

        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        timeLimit.pass()
        _ = await backup.value

        #expect(await backups.status().failure == .tookTooLong)
        #expect(try lab.backupNames() == earlier)

        lab.clock.advance(bySeconds: 60)
        await backups.backUp()
        #expect(await backups.status().failure == nil)
        gate.open()
        try await waitUntil { gate.allEnded }
        try lab.requireNoHarm(to: earlier, "\(stuck)")
        #expect(try lab.backupNames().count == 5)
    }

    @Test func aStalledNASIsReportedAsDisconnected() async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        let gate = StalledReads()
        defer { gate.open() }
        lab.connection.setReadResult(.failed)
        lab.files.intercept { call, _ in if call == .write { try gate.block() } }
        let timeLimit = ManualTimeLimit()
        let backups = lab.makeBackups(reader: NASReader(
            maxReads: 1, maxThreads: 4, afterTimeLimit: { timeLimit.schedule($0) }
        ))

        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        timeLimit.pass()
        _ = await backup.value

        #expect(await backups.status().failure == .notConnected)
    }

    @Test func aVolumeThatIsNotFoundInTimeIsDisconnected() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        let timeLimit = ManualTimeLimit()
        let backups = lab.makeBackups(reader: NASReader(
            maxReads: 1, maxThreads: 4, afterTimeLimit: { timeLimit.schedule($0) }
        ))
        lab.connection.setBeforeMountLookup { try? gate.block() }

        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        timeLimit.pass()

        #expect(await !backup.value)
        #expect(await backups.status().failure == .notConnected)
        #expect(await backups.isBackupDue(), "it is tried again within minutes")
    }

    /// It says nothing about the NAS, so what is known about the one before stays.
    /// - Parameter step: Nil for the look for the volume.
    @Test(arguments: [nil, .listFiles, .write, .read] as [BackupCall?])
    func aCanceledBackupIsNoOutage(step: BackupCall?) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let backups = lab.makeBackups()
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        await backups.backUp()
        let before = await backups.status()
        #expect(before.failure == .noPermission)
        lab.clock.advance(bySeconds: 2 * CatalogBackups.retryDelay)

        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, _ in if call == step { try gate.block() } }
        if step == nil {
            lab.connection.setBeforeMountLookup { try? gate.block() }
        }
        let backup = Task { await backups.backUp(onlyWhereDue: true) }
        try await gate.waitForBlocked(1)
        backup.cancel()

        #expect(await !backup.value)
        #expect(await backups.status() == before)
        #expect(await backups.isBackupDue())
        #expect(try lab.backupNames() == earlier)

        gate.open()
        #expect(await backups.backUp())
        #expect(await backups.status().failure == nil)
        try lab.requireNoHarm(to: earlier, "after canceling")
    }

    /// Checking the copy can take a while, and nobody can end SQLite's work on its thread.
    @Test func aBackupCanBeCanceledWhileItsCopyIsChecked() async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let gate = StalledReads()
        defer { gate.open() }
        lab.copier.intercept { try gate.block() }
        let backups = lab.makeBackups()

        let backup = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        backup.cancel()
        #expect(await !backup.value)
        #expect(gate.blockedCount == 1, "nothing waited for the check")
        #expect(try lab.fileNames() == earlier)

        gate.open()
        lab.copier.intercept(nil)
        #expect(await backups.backUp())
        try lab.requireNoHarm(to: earlier, "after canceling")
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.temporaryDirectory.path).isEmpty)
    }

    @Test func onlyOneBackupIsMadeAtATime() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, _ in if call == .write { try gate.block() } }
        let backups = lab.makeBackups()

        let first = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        await backups.backUp()
        #expect(lab.files.count(of: .listFiles) == 1)
        gate.open()
        _ = await first.value

        #expect(try lab.backupNames().count == 1)
    }

    @Test func filesChidoriDidNotMakeStay() async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let old = CatalogBackupName(time: lab.clock.now - 900 * BackupLab.day, catalogNumber: 1)
        let foreign = [
            "notes.txt", "copy of \(old.fileName)", "\(old.fileName).txt", "x.unfinished",
            "chidori-0.0.2-catalog-v1-20200105T190000Z.sqlite",
            "chidori-20200105T190000Z-catalog-v01.sqlite",
        ]
        for name in foreign {
            try Data(name.utf8).write(to: lab.folder.appendingPathComponent(name))
        }
        // Folders, although chidori would use such names for files.
        let folders = [old.fileName, old.unfinishedFileName(id: UUID())]
        for name in folders {
            try FileManager.default.createDirectory(
                at: lab.folder.appendingPathComponent(name), withIntermediateDirectories: false
            )
        }
        let unfinished = old.unfinishedFileName(id: UUID())
        try Data().write(to: lab.folder.appendingPathComponent(unfinished))

        await lab.makeBackups().backUp()

        let names = try lab.fileNames()
        #expect(names.isSuperset(of: foreign + folders))
        #expect(try foreign.allSatisfy(lab.isUnchanged))
        #expect(!names.contains(unfinished))
        // The new backup replaced the oldest of the five.
        #expect(names.intersection(earlier).count == 4)
        #expect(names.count == foreign.count + folders.count + 5)
    }

    @Test func anOldBackupThatCannotBeRemovedDoesNotFailTheNewOne() async throws {
        let lab = try BackupLab()
        _ = try lab.addEarlierBackups()
        lab.files.intercept { call, _ in if call == .remove { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()
        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0))
        #expect(try lab.fileNames().count == 6)

        lab.files.intercept(nil)
        lab.clock.advance(bySeconds: BackupLab.day)
        await backups.backUp()
        #expect(try lab.fileNames().count == 5)
    }

    @Test func twoBackupsInTheSameSecondAreBothKept() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()

        await backups.backUp()
        await backups.backUp()

        #expect(await backups.status().failure == nil)
        #expect(try lab.backupNames().count == 2)
    }

    @Test func aClockSetBackDoesNotStopBackups() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        for _ in 0..<5 {
            await backups.backUp()
            lab.clock.advance(bySeconds: BackupLab.day)
        }
        lab.clock.jump(bySeconds: -400 * BackupLab.day)
        #expect(await backups.isBackupDue())

        await backups.backUp()

        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0))
        #expect(await !backups.isBackupDue())
        let new = CatalogBackupName(time: lab.clock.now, catalogNumber: CatalogDatabase.catalogNumber, annotationCount: 31)
        #expect(try lab.backupNames().contains(new.fileName))
        #expect(try lab.backupNames().count == 5)
    }

    /// chidori runs for a week without being quit, on a Mac that never sleeps.
    @Test func thereIsOneBackupForEachDay() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        var made = 0
        for _ in 0..<(7 * 24 * 12) {
            if await backups.isBackupDue() {
                await backups.backUp()
                made += 1
            }
            #expect(await !backups.status().isOverdue)
            lab.clock.advance(bySeconds: 5 * 60)
        }

        #expect(made == 7)
        #expect(try lab.backupNames().count == 5)
    }

    /// As after starting with an empty catalog, which goes on with the same backup folder.
    @Test func backupsOfANewCatalogDoNotPushOutTheOnesWithLabels() async throws {
        let lab = try BackupLab()
        func makeBackups(_ count: Int, of catalog: CatalogDatabase) async {
            let backups = CatalogBackups(
                store: catalog, copier: catalog, files: lab.files, iCloud: lab.iCloud, connection: lab.connection,
                settings: lab.settings, clock: lab.clock, randomSeed: 1)
            await backups.setCopiesToICloud(true)
            for _ in 0..<count {
                await backups.backUp()
                lab.clock.advance(bySeconds: BackupLab.day)
            }
        }
        await makeBackups(6, of: lab.catalog)
        let old = try lab.backupNames()
        try #require(old.count == 5)

        let new = try CatalogDatabase(path: lab.url.appendingPathComponent("catalog/new.sqlite").path)
        let root = try new.addRootFolder(AddRootFolderCommand(
            volumeIdentity: lab.libraryShare, rootPath: try RelativePath("Library")))
        _ = try new.setFolderColorLabel(folderID: root.id, label: .red)
        await makeBackups(7, of: new)

        let newestOld = try #require(old.max())
        #expect(try lab.backupNames().count == 6)
        #expect(try lab.backupNames().intersection(old) == [newestOld])
        #expect(lab.iCloudNames() == (try lab.backupNames()))
        #expect(try lab.restore(newestOld) == UserWork(in: lab.catalog))

        // The old one again, as after restoring a backup.
        await makeBackups(5, of: lab.catalog)
        #expect(try lab.backupNames().count == 5)
        #expect(lab.iCloudNames().count == 5)
    }

    /// One number stands for everything, so as many new labels make up for the collections.
    @Test(arguments: [0, 40])
    func theBackupWithDeletedCollectionsStaysUnlessMoreWasAdded(newLabels: Int) async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        let collections = try (1...30).map {
            try lab.catalog.createSmartCollection(
                named: CollectionName("Collection \($0)"), rules: RuleTree(.kind(.photo)), inFolder: nil).id
        }
        #expect(await backups.backUp())
        let withCollections = try #require(try lab.backupNames().first)

        for id in collections {
            try lab.catalog.deleteSmartCollection(id)
        }
        let unlabeled = try lab.catalog.mediaItems(inFolder: 1).filter { $0.colorLabel == nil }.map(\.id)
        _ = try lab.catalog.setMediaItemColorLabels(ids: Array(unlabeled.prefix(newLabels)), label: .green)
        for _ in 0..<6 {
            lab.clock.advance(bySeconds: BackupLab.day)
            #expect(await backups.backUp())
        }

        for names in [try lab.backupNames(), lab.iCloudNames()] {
            #expect(names.contains(withCollections) == (newLabels == 0))
            #expect(names.count == (newLabels == 0 ? 6 : 5))
        }
    }

    /// Nobody knows how much is in the ones from before the names said it.
    @Test func theNewestBackupWithoutACountStays() async throws {
        let lab = try BackupLab()
        let newest = try #require(try lab.addEarlierBackups().max())
        let backups = lab.makeBackups()
        for _ in 0..<7 {
            await backups.backUp()
            lab.clock.advance(bySeconds: BackupLab.day)
        }
        #expect(try lab.backupNames().count == 6)
        #expect(try lab.backupNames().contains(newest))
    }

    @Test func aMissedBackupIsMadeAsSoonAsTheNASIsBack() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        lab.connection.setMount(nil, of: lab.share)
        #expect(await backups.isBackupDue())
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)

        lab.clock.advance(bySeconds: 5 * 60)
        lab.connection.setMount(lab.mount, of: lab.share)
        #expect(await backups.isBackupDue())
        await backups.backUp()

        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location, lastBackup: lab.clock.now, lastBackupDuration: 0))
    }

    /// Each attempt copies the whole catalog.
    @Test func afterAnotherFailureTheDailyBackupWaitsAnHour() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.nasFull } }
        await backups.backUp()

        #expect(await !backups.isBackupDue())
        lab.clock.advance(bySeconds: 59 * 60)
        #expect(await !backups.isBackupDue())
        lab.clock.advance(bySeconds: 60)
        #expect(await backups.isBackupDue())
    }

    @Test func missingBackupsAreReportedAfterADayAndAfterThree() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        lab.connection.setMount(nil, of: lab.share)
        #expect(await !backups.status().isOverdue)
        lab.clock.advance(bySeconds: BackupLab.day)
        #expect(await backups.status().isOverdue)

        lab.connection.setMount(lab.mount, of: lab.share)
        await backups.backUp()
        #expect(await !backups.status().isOverdue)
        lab.clock.advance(bySeconds: 3 * BackupLab.day - 1)
        #expect(await !backups.status().isOverdue)
        lab.clock.advance(bySeconds: 1)
        // Also after chidori was opened again.
        #expect(await lab.makeBackups().status().isOverdue)
    }

    @Test func aCatalogThatCannotBeReadIsReported() async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        // A name that isn't a valid path, as after a damage.
        try lab.breakRootFolder()
        let backups = lab.makeBackups()

        #expect(await !backups.isBackupDue())
        await backups.backUp()

        #expect(await backups.status().failure == .catalogNotCopied)
        #expect(await !backups.status().isCatalogDamaged)
        #expect(try lab.fileNames() == earlier)
    }

    /// Both the schedule and Back Up Now find it.
    @Test(arguments: [false, true])
    func aCatalogWhoseRootFolderIsDamagedIsReportedAsDamaged(isScheduled: Bool) async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let backups = lab.makeBackups(store: try lab.damageRootFolder())

        if isScheduled {
            #expect(await !backups.isBackupDue())
        } else {
            #expect(await !backups.backUp())
        }

        #expect(await backups.status().isCatalogDamaged)
        #expect(await backups.status().failure == .catalogDamaged)
        #expect(lab.settings.loadDamagedCatalog() != nil)
        #expect(try lab.fileNames() == earlier)
    }

    @Test(arguments: [false, true])
    func withoutAnOpenCatalogTheNewestBackupIsFoundAndNoneMade(isDamaged: Bool) async throws {
        let lab = try BackupLab()
        await lab.makeBackups().backUp()
        let names = try lab.backupNames()
        lab.clock.advance(bySeconds: 2 * BackupLab.day)
        let backups = lab.makeBackupsWithoutCatalog(isDamaged: isDamaged)

        let status = await backups.status()
        #expect(status.isCatalogDamaged == isDamaged)
        #expect(status.folder == lab.location && status.lastBackup != nil)
        #expect(await backups.newestBackup() == NewestBackup(
            path: lab.folder.appendingPathComponent(try #require(names.first)).path))
        #expect(await !backups.isBackupDue())
        #expect(await !backups.backUp())
        #expect(try lab.backupNames() == names)
        #expect(await backups.status() == status)
    }

    @Test func withoutALibraryThereIsNothingToBackUp() async throws {
        let lab = try BackupLab()
        let empty = try CatalogDatabase(path: ":memory:")
        let backups = CatalogBackups(
            store: empty, copier: empty, files: lab.files, iCloud: lab.iCloud, connection: lab.connection,
            settings: lab.settings, clock: lab.clock, randomSeed: 1
        )

        #expect(await !backups.isBackupDue())
        await backups.backUp()

        #expect(await backups.status().failure == nil)
        #expect(try lab.fileNames().isEmpty)
    }

    @Test func withoutABackupFolderNoneIsMadeAndNothingFailed() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()

        #expect(await !backups.isBackupDue())
        await backups.backUp()
        lab.clock.advance(bySeconds: 9 * BackupLab.day)

        #expect(await backups.status() == CatalogBackupStatus(folder: nil))
        #expect(lab.files.count(of: .listFiles) == 0)
    }

    @Test func choosingAFolderMakesABackupDueThere() async throws {
        let lab = try BackupLab(choosesFolder: false)
        let backups = lab.makeBackups()

        try await backups.setFolder(lab.location)

        #expect(await backups.status() == CatalogBackupStatus(folder: lab.location))
        #expect(await backups.isBackupDue())
        await backups.backUp()
        #expect(try lab.backupNames().count == 1)
        // Also after chidori was opened again.
        #expect(await lab.makeBackups().status().folder == lab.location)
        // A day without a backup is long enough to say so.
        try await backups.setFolder(lab.makeFolder("another"))
        lab.clock.advance(bySeconds: BackupLab.day)
        #expect(await backups.status().isOverdue)
    }

    @Test func aFolderOnThisMacIsRefused() async throws {
        let lab = try BackupLab()
        let disk = try #require(VolumeIdentity(localUUID: UUID().uuidString))

        await #expect(throws: BackupFolderError.onThisMac) {
            try await lab.makeBackups().setFolder(
                FolderLocation(volumeIdentity: disk, relativePath: RelativePath("backups"))
            )
        }
        #expect(lab.settings.loadFolder() == lab.location)
    }

    @Test func aFolderInsideTheLibraryIsRefused() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        for path in ["Library", "library", "Library/2024", "LIBRARY/a/b"] {
            await #expect(throws: BackupFolderError.insideLibrary, "\(path)") {
                try await backups.setFolder(
                    FolderLocation(volumeIdentity: lab.libraryShare, relativePath: RelativePath(path))
                )
            }
        }
        #expect(lab.settings.loadFolder() == lab.location)

        // Next to the library, or with the same path on another share.
        for (share, path) in [(lab.libraryShare, "Library backups"), (lab.share, "Library/a")] {
            let folder = FolderLocation(volumeIdentity: share, relativePath: try RelativePath(path))
            try await backups.setFolder(folder)
            #expect(lab.settings.loadFolder() == folder)
        }
    }

    /// The folder was chosen first, and then the library was added again with a
    /// folder above it.
    @Test func aBackupFolderThatIsInTheLibraryNowIsNotUsed() async throws {
        let lab = try BackupLab()
        lab.settings.saveFolder(
            FolderLocation(volumeIdentity: lab.libraryShare, relativePath: try RelativePath("Library/a"))
        )
        lab.connection.setMount(lab.mount, of: lab.libraryShare)
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .folderInsideLibrary)
        #expect(lab.files.count(of: .listFiles) == 0)
    }

    /// The default lab never connects the library's share.
    @Test func onlyTheShareWithTheBackupFolderMatters() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.backUp()
        #expect(await backups.status().failure == nil)

        lab.connection.setMount(nil, of: lab.share)
        lab.connection.setMount(lab.mount, of: lab.libraryShare)
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)
    }

    @Test func aMissingFolderIsReportedAndFoundAgain() async throws {
        let lab = try BackupLab()
        let earlier = try lab.addEarlierBackups()
        let moved = lab.url.appendingPathComponent("nas/moved")
        try FileManager.default.moveItem(at: lab.folder, to: moved)
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .folderMissing)
        #expect(!FileManager.default.fileExists(atPath: lab.folder.path))
        // Looking for it costs nothing, so there is no need to wait an hour.
        try FileManager.default.moveItem(at: moved, to: lab.folder)
        #expect(await backups.isBackupDue())
        await backups.backUp()
        #expect(await backups.status().failure == nil)
        try lab.requireNoHarm(to: earlier, "after the folder was back")
    }

    /// A share without the library has no photo to read. The newest backup shows
    /// as well whether the NAS answers.
    @Test func theNewestBackupShowsWhetherAShareWithoutTheLibraryAnswers() async throws {
        let lab = try BackupLab()
        let newest = try #require(try lab.addEarlierBackups().max())
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()
        #expect(await backups.status().failure == .noPermission)
        #expect(lab.connection.readPaths == [lab.folder.appendingPathComponent(newest).path])

        lab.connection.setReadResult(.failed)
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)

        // Gone together with a renamed folder, it proves nothing either way.
        lab.connection.setReadResult(.gone)
        await backups.backUp()
        #expect(await backups.status().failure == .noPermission)

        // In an outage a folder can seem to be missing.
        lab.connection.setReadResult(.failed)
        lab.files.intercept { call, _ in if call == .listFiles { throw CatalogBackupError.folderMissing } }
        await backups.backUp()
        #expect(await backups.status().failure == .notConnected)
    }

    @Test func withoutAnyKnownFileTheMountDecides() async throws {
        let lab = try BackupLab()
        lab.connection.setReadResult(.failed)
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .noPermission)
        #expect(lab.connection.readPaths.isEmpty)
    }

    @Test func aPhotoShowsWhetherTheLibrarysShareAnswers() async throws {
        let lab = try BackupLab()
        lab.settings.saveFolder(FolderLocation(
            volumeIdentity: lab.libraryShare, relativePath: lab.location.relativePath
        ))
        lab.connection.setMount(lab.mount, of: lab.libraryShare)
        lab.connection.setReadResult(.failed)
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .notConnected)
        #expect(lab.connection.readPaths.allSatisfy { $0.contains("/nas/Library/") })
        #expect(!lab.connection.readPaths.isEmpty)
    }

    /// The same seed reads the same photos, so a test can repeat what happened.
    @Test func theSeedDecidesWhichPhotosAreRead() async throws {
        func photosRead(seed: UInt64) async throws -> [Substring] {
            let lab = try BackupLab()
            lab.settings.saveFolder(FolderLocation(
                volumeIdentity: lab.libraryShare, relativePath: lab.location.relativePath
            ))
            lab.connection.setMount(lab.mount, of: lab.libraryShare)
            lab.connection.setReadResult(.gone)
            lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
            await lab.makeBackups(randomSeed: seed).backUp()
            return lab.connection.readPaths.compactMap { $0.split(separator: "/").last }
        }

        let photos = try await photosRead(seed: 1)
        #expect(photos.count == 3)
        #expect(try await photosRead(seed: 1) == photos)
        #expect(try await photosRead(seed: 2) != photos)
    }

    /// After a folder of the library was renamed, its photos are gone. That isn't an outage,
    /// so the reason stays, and with it the hour until the next attempt.
    @Test func aRenamedFolderOfTheLibraryIsNotAnOutage() async throws {
        let lab = try BackupLab()
        lab.settings.saveFolder(FolderLocation(
            volumeIdentity: lab.libraryShare, relativePath: lab.location.relativePath
        ))
        lab.connection.setMount(lab.mount, of: lab.libraryShare)
        let root = try #require(try lab.catalog.rootFolder())
        try lab.catalog.markMediaItemsMissing(ids: lab.catalog.mediaItems(inFolder: root.id).map(\.id))
        // So many in one of them that random choices alone would hardly find the other photo.
        for (name, count) in [("Renamed", 500), ("Other", 1)] {
            let folder = try lab.catalog.seedFolder(parentID: root.id, path: "Library/\(name)", indexState: .indexed)
            try lab.catalog.upsertMediaItems((1...count).map { number in
                try MediaItemDraft(
                    volumeID: root.volumeID, folderID: folder.id, kind: .photo,
                    path: try RelativePath("Library/\(name)/\(number).jpg"), metadata: .photo(try PhotoMetadata()),
                    fileSize: 10, modifiedAt: 1_000, dateAdded: 2_000
                )
            })
        }
        lab.connection.setReadResult(.gone)
        lab.connection.setReadResult(.succeeded, atPath: lab.mount.path + "/Library/Other/1.jpg")
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .noPermission)
        #expect(await !backups.isBackupDue())
    }

    /// If the catalog can't say which photos there are, nobody knows whether the NAS answers.
    /// The first reason stays then.
    @Test func aCatalogThatCannotNameAPhotoIsNotAnOutage() async throws {
        let lab = try BackupLab()
        lab.settings.saveFolder(FolderLocation(
            volumeIdentity: lab.libraryShare, relativePath: lab.location.relativePath
        ))
        lab.connection.setMount(lab.mount, of: lab.libraryShare)
        lab.connection.setReadResult(.failed)
        try lab.breakPhotoNames()
        lab.files.intercept { call, _ in if call == .write { throw CatalogBackupError.noPermission } }
        let backups = lab.makeBackups()

        await backups.backUp()

        #expect(await backups.status().failure == .noPermission)
        #expect(lab.connection.readPaths.isEmpty)
    }

    @Test func anotherFolderGetsABackupAtOnceAndTheFirstOneKeepsItsFiles() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.backUp()
        let first = try lab.fileNames()
        let other = try lab.makeFolder("another/place")

        try await backups.setFolder(other)
        #expect(await backups.status() == CatalogBackupStatus(folder: other))
        #expect(await backups.isBackupDue())
        await backups.backUp()

        #expect(try lab.fileNames() == first)
        #expect(try FileManager.default.contentsOfDirectory(
            atPath: lab.url.appendingPathComponent("nas/another/place").path).count == 1)
        // Choosing the same folder again changes nothing.
        try await backups.setFolder(other)
        #expect(await !backups.isBackupDue())
    }

    @Test func aBackupThatWasRunningDoesNotCountForAFolderChosenMeanwhile() async throws {
        let lab = try BackupLab()
        let gate = StalledReads()
        defer { gate.open() }
        lab.files.intercept { call, _ in if call == .write { try gate.block() } }
        let backups = lab.makeBackups()
        let other = try lab.makeFolder("another")

        let running = Task { await backups.backUp() }
        try await gate.waitForBlocked(1)
        try await backups.setFolder(other)
        gate.open()
        _ = await running.value

        #expect(try lab.backupNames().count == 1)
        #expect(await backups.status() == CatalogBackupStatus(folder: other))
        #expect(await backups.isBackupDue())
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}
