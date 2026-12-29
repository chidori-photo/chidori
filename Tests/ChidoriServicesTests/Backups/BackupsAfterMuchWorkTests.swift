// Covers "I change a lot" and what follows it in features/catalog/catalog-backup.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let minute: TimeInterval = 60
private let hour: TimeInterval = 60 * minute

private extension BackupLab {
    /// Changes 500 photos in three commands if all have the same label before. There are as many labels, ratings and keywords
    /// afterwards as before, so only counting the changes shows it.
    func changeMuch() throws {
        let photos = try catalog.mediaItems(inFolder: 1)
        for count in [200, 200, 100] {
            let shown = try catalog.mediaItems(ids: photos.prefix(count).map(\.id))
            let isRed = shown.first?.colorLabel == .red
            _ = try catalog.setMediaItemColorLabels(shown, label: isRed ? .green : .red)
        }
    }

    /// Lets time pass, and does what chidori does every few minutes meanwhile.
    func wait(_ time: TimeInterval, _ backups: CatalogBackups) async {
        for _ in 0..<Int(time / (5 * minute)) {
            clock.advance(bySeconds: 5 * minute)
            await check(backups)
        }
    }

    /// Both places with their backups. The first ones are from two hours ago.
    static func withBackups() async throws -> (BackupLab, CatalogBackups) {
        let lab = try BackupLab()
        let photos = try lab.catalog.mediaItems(inFolder: 1)
        _ = try lab.catalog.setMediaItemColorLabels(photos, label: .green)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        try #require(try lab.backupNames().count == 1 && lab.iCloudNames().count == 1)
        await lab.wait(2 * hour, backups)
        try #require(await backups.status().lastBackup == lab.clock.now - 2 * hour)
        return (lab, backups)
    }

    /// When the last backup was made in both places.
    func lastBackups() -> [Date?] { [settings.loadHistory().lastBackup, settings.loadICloudCopies().lastCopy] }
}

@Suite(.timeLimit(.minutes(2)))
struct BackupsAfterMuchWorkTests {
    @Test func thereIsAnotherBackupOnceIHaveChangedNothingForAFewMinutes() async throws {
        let (lab, backups) = try await BackupLab.withBackups()
        let (before, earlier) = (lab.lastBackups(), try lab.backupNames())
        try lab.changeMuch()
        await lab.check(backups)
        lab.clock.advance(bySeconds: 2 * minute)
        await lab.check(backups)
        #expect(lab.lastBackups() == before)

        lab.clock.advance(bySeconds: minute)
        await lab.check(backups)

        let made = lab.clock.now
        #expect(lab.lastBackups() == [made, made])
        let name = try #require(try lab.backupNames().subtracting(earlier).first)
        #expect(try lab.backupNames() == earlier.union([name]), "the earlier one of today stays")
        #expect(lab.iCloudNames() == earlier.union([name]))
        #expect(try lab.restore(name) == UserWork(in: lab.catalog))
        // One is enough, and the daily one comes a day after it.
        await lab.wait(24 * hour - 5 * minute, backups)
        #expect(lab.lastBackups() == [made, made])
        await lab.wait(5 * minute, backups)
        #expect(lab.lastBackups() == [made + 24 * hour, made + 24 * hour])
    }

    /// There are as many labels afterwards as before, so their number doesn't show the mistake.
    @Test func theBackupFromBeforeABigMistakeStaysUntilTheNextDay() async throws {
        let lab = try BackupLab()
        let root = try #require(try lab.catalog.rootFolder())
        try lab.catalog.upsertMediaItems((201...600).map { number in
            try MediaItemDraft(
                volumeID: root.volumeID, folderID: root.id, kind: .photo,
                path: try RelativePath("Library/\(number).jpg"),
                metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
                fileSize: 10, modifiedAt: 1_000, dateAdded: 2_000)
        })
        func labelAll(_ label: ChidoriDomain.Label) throws {
            let photos = try lab.catalog.mediaItems(inFolder: root.id)
            try #require(photos.count == 600)
            _ = try lab.catalog.setMediaItemColorLabels(photos, label: label)
        }
        try labelAll(.green)
        let good = try UserWork(in: lab.catalog)
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        await lab.check(backups)
        let morning = try #require(try lab.backupNames().first)
        try #require(lab.iCloudNames() == [morning])
        await lab.wait(2 * hour, backups)

        try labelAll(.red)
        await lab.wait(5 * minute, backups)

        let names = try lab.backupNames()
        #expect(names.count == 2 && names.contains(morning))
        #expect(Set(names.map { CatalogBackupName(fileName: $0)?.annotationCount }).count == 1)
        #expect(lab.iCloudNames() == names)
        #expect(try lab.restore(morning) == good)
        #expect(try lab.restore(morning, from: lab.iCloudFolder) == good)

        lab.clock.advance(bySeconds: BackupLab.day)
        await lab.check(backups)
        let nextDay = try lab.backupNames()
        #expect(nextDay.count == 2 && nextDay.intersection(names) == names.subtracting([morning]))
        #expect(lab.iCloudNames() == nextDay)
    }

    @Test func undoingMuchIsMuchWorkToo() async throws {
        let (lab, backups) = try await BackupLab.withBackups()
        let photos = try lab.catalog.mediaItems(inFolder: 1)
        let label = try lab.catalog.setMediaItemColorLabels(photos, label: .red).change
        let rating = try lab.catalog.setMediaItemRatings(photos, rating: .rejected).change
        // Not yet enough.
        await lab.wait(hour, backups)
        let before = lab.lastBackups()
        await backups.backUp()
        await lab.wait(hour, backups)
        try #require(lab.lastBackups() != before)

        _ = try lab.catalog.undo(.colorLabels(label))
        let redo = try lab.catalog.undo(.ratings(rating)).change
        await lab.wait(5 * minute, backups)
        #expect(lab.lastBackups() != [lab.clock.now, lab.clock.now])
        _ = try lab.catalog.undo(redo)
        await lab.wait(5 * minute, backups)
        #expect(lab.lastBackups() == [lab.clock.now, lab.clock.now])
    }

    /// Much is changed every ten minutes, from 3 in the morning until 11 at night.
    @Test func aBusyDayHasOneBackupAnHourAtMostAndKeepsThoseOfEarlierDays() async throws {
        let lab = try BackupLab()
        let backups = lab.makeBackups()
        await backups.setCopiesToICloud(true)
        for _ in 0..<5 {
            await lab.check(backups)
            lab.clock.advance(bySeconds: BackupLab.day)
        }
        let earlier = Set(try lab.backupNames().sorted().suffix(4))

        var times: [Date] = []
        for _ in 0..<(20 * 6) {
            try lab.changeMuch()
            await lab.wait(10 * minute, backups)
            if let last = lab.lastBackups()[0], last != times.last { times.append(last) }
            #expect(try lab.backupNames().isSuperset(of: earlier))
            #expect(lab.iCloudNames().isSuperset(of: earlier))
        }

        #expect(zip(times, times.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= hour })
        #expect((15...20).contains(times.count))
        // All of today, in both places.
        let names = try lab.backupNames()
        #expect(names.count == 4 + times.count)
        #expect(lab.iCloudNames() == names)

        lab.clock.advance(bySeconds: BackupLab.day)
        await lab.check(backups)
        let nextDay = try lab.backupNames()
        #expect(nextDay.count == 5)
        #expect(nextDay.intersection(names) == Set(names.sorted().suffix(1) + earlier.sorted().suffix(3)))
        #expect(lab.iCloudNames() == nextDay)
    }

    @Test func theCountSurvivesQuitting() async throws {
        let (lab, _) = try await BackupLab.withBackups()
        try lab.changeMuch()
        lab.clock.advance(bySeconds: 5 * minute)
        let reopened = lab.makeBackups()
        #expect(await reopened.isBackupDue())
        await lab.check(reopened)
        #expect(await !lab.makeBackups().isBackupDue())
    }

    /// Each place has its own count, as it has its own last backup.
    @Test func withoutTheNASItsBackupIsMadeUpFor() async throws {
        let (lab, backups) = try await BackupLab.withBackups()
        let before = lab.lastBackups()
        lab.connection.setMount(nil, of: lab.share)
        try lab.changeMuch()
        await lab.wait(3 * hour, backups)
        let copied = try #require(lab.lastBackups()[1])
        let first = try #require(before[1])
        #expect(copied > first)
        #expect(lab.lastBackups()[0] == before[0])

        lab.connection.setMount(lab.mount, of: lab.share)
        await lab.wait(5 * minute, backups)
        #expect(lab.lastBackups() == [lab.clock.now, copied])
    }

    /// Restoring a backup puts another catalog in the place of this one.
    @Test func anotherCatalogIsBackedUpSoon() async throws {
        let (lab, _) = try await BackupLab.withBackups()
        lab.copier.restoreBackup()
        let backups = lab.makeBackups()
        await lab.check(backups)
        #expect(lab.lastBackups() != [lab.clock.now, lab.clock.now])
        await lab.wait(5 * minute, backups)
        let made = lab.clock.now
        #expect(lab.lastBackups() == [made, made])
        await lab.wait(5 * hour, lab.makeBackups())
        #expect(lab.lastBackups() == [made, made])
    }

    /// Nobody knows whether that is in the copy.
    @Test func whatIChangeDuringABackupCountsForTheNextOne() async throws {
        let (lab, backups) = try await BackupLab.withBackups()
        lab.copier.intercept { try lab.changeMuch() }
        await backups.backUp()
        lab.copier.intercept(nil)
        await lab.wait(55 * minute, backups)
        #expect(lab.lastBackups() == [lab.clock.now - 55 * minute, lab.clock.now - 55 * minute])
        await lab.wait(5 * minute, backups)
        #expect(lab.lastBackups() == [lab.clock.now, lab.clock.now])
    }

    /// The first one of the next day replaces all but the last of them, but only once that is checked.
    @Test(arguments: [BackupCall.write, .read, .rename])
    func theEarlierBackupsOfADayStayUntilTheNextOneIsChecked(failing: BackupCall) async throws {
        let (lab, backups) = try await BackupLab.withBackups()
        try lab.changeMuch()
        await lab.wait(5 * minute, backups)
        let earlier = try lab.backupNames()
        try #require(earlier.count == 2)
        lab.clock.advance(bySeconds: BackupLab.day)
        lab.files.intercept { if $0 == failing, $1 == 1 { throw CatalogBackupError.nasFailed } }
        await lab.wait(5 * minute, backups)
        #expect(await backups.status().failure == .nasFailed)
        #expect(try lab.backupNames() == earlier)

        // Whatever is removed then, the new one is there.
        let (removals, tooEarly) = (Counter(), Counter())
        lab.files.intercept { call, _ in
            guard call == .remove else { return }
            removals.increment()
            if try lab.backupNames().isSubset(of: earlier) { tooEarly.increment() }
        }
        await lab.wait(hour, backups)
        lab.files.intercept(nil)
        #expect(removals.value > 0 && tooEarly.value == 0)
        #expect(try lab.backupNames().intersection(earlier) == [#require(earlier.max())])
        #expect(try lab.backupNames().count == 2)
    }
}
