// Covers what the Settings window shows while it stays open, in
// features/catalog/catalog-backup.feature.
#if DEBUG
import Foundation
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// When every backup here is made.
private let backupTime = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private extension BackupApp {
    /// Opens the library with iCloud Drive switched on, where no copy was made yet.
    func startWithICloud() async {
        settings.saveICloudCopies(ICloudCopyHistory(turnedOn: backupTime))
        await model.start()
        // It would find that this catalog is fine.
        await model.catalogCheck?.value
        await model.refreshCatalogBackupStatus()
    }

    /// Opens the settings, which then ask once about iCloud Drive.
    func openSettings() async -> OffscreenWindow {
        let asks = iCloud.askCount
        let window = OffscreenWindow(BackupSettings(model: model, now: { backupTime }))
        await waitUntil { iCloud.askCount > asks }
        return window
    }

    func letGo() {
        iCloud.letGo()
        files.letGo()
    }
}

@MainActor
@Test(.timeLimit(.minutes(10)))
func settingsShowEachNewBackupAsSoonAsItsPlaceIsDone() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    defer { app.letGo() }
    let model = app.model
    await app.startWithICloud()
    let window = await app.openSettings()
    defer { window.close() }
    await waitUntilMainThreadIsIdle()
    #expect(window.spokenNames(.staticText).filter { $0 == "None yet" }.count == 2)
    #expect(app.uploadPauses.startedCount == 0, "there is no copy to upload")
    model.backupsNotShown = "No backup was found."

    app.iCloud.hold()
    app.files.hold(.cleaningUp)
    let backup = Task { await model.backUpCatalogNow() }
    await waitUntil { app.iCloud.isWaiting }
    await waitUntilMainThreadIsIdle()
    let onNAS = CatalogBackupText.lastBackup(CatalogBackupStatus(folder: nil, lastBackup: backupTime), now: backupTime)
    var texts = window.spokenNames(.staticText)
    #expect(texts.contains(onNAS))
    #expect(texts.first == "There is no backup in iCloud Drive yet. chidori makes one by itself.")
    #expect(texts.filter { $0 == "None yet" }.count == 1, "nothing is said about iCloud Drive that isn't so")
    #expect(model.backupsNotShown == nil, "now there is one")
    #expect(model.isBackingUpCatalog)

    // The copy is there, and only chidori's own temporary file is still to be removed.
    app.iCloud.letGo()
    await waitUntil { app.files.isWaiting }
    await waitUntilMainThreadIsIdle()
    texts = window.spokenNames(.staticText)
    #expect(texts.contains("\(onNAS), not uploaded yet"))
    #expect(model.isBackingUpCatalog)

    app.files.letGo()
    #expect(await backup.value == CatalogBackupText.backedUp)
    #expect(!model.isBackingUpCatalog)
}

extension WindowTests {
    enum BackupTrouble: CaseIterable {
        case folder, iCloud, damage
    }

    /// The main window is open too, and says new problems by itself.
    @Test(.timeLimit(.minutes(10)), arguments: BackupTrouble.allCases)
    func aProblemInOnePlaceIsShownAtOnceAndSaidOnceAtTheEnd(trouble: BackupTrouble) async throws {
        let app = try BackupApp(copier: trouble == .damage ? DamagedCatalogCopier() : nil)
        defer { app.remove() }
        defer { app.letGo() }
        let model = app.model
        await app.startWithICloud()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let main = await HostedApp(model)
        defer { main.close() }
        let settings = await app.openSettings()
        defer { settings.close() }
        #expect(await announcements.said(in: main) == [])

        switch trouble {
        case .folder:
            app.files.setFailure(.nasFull)
            app.iCloud.hold()
        case .iCloud:
            app.iCloud.isSignedIn = false
            app.files.hold(.cleaningUp)
        case .damage:
            app.iCloud.hold()
        }
        try #require(settings.pressButton("Back Up Now"))
        await waitUntil { app.iCloud.isWaiting || app.files.isWaiting }
        #expect(await announcements.said(in: main) == [], "the backup hasn't ended")
        let shown = settings.spokenNames(.staticText).first
        #expect(model.isBackingUpCatalog)

        app.letGo()
        await waitUntil { !model.isBackingUpCatalog }
        let status = try #require(model.catalogBackupStatus)
        let problem = try #require(CatalogBackupText.failures(status))
        let spoken = "\(trouble == .damage ? "Urgent" : "Problem"): \(problem)"
        #expect(shown == spoken)
        #expect(await announcements.said(in: main) == [spoken])

        // The next backup ends in the same way, which is no news.
        app.files.hold(.cleaningUp)
        let next = Task { await model.backUpCatalog() }
        await waitUntil { app.files.isWaiting }
        #expect(await announcements.said(in: main) == [])
        app.letGo()
        #expect(await !next.value)
        #expect(await announcements.said(in: main) == [])
    }
}

@MainActor
@Test(.timeLimit(.minutes(10)))
func settingsNoticeByThemselvesWhenACopyIsUploaded() async throws {
    let before = ICloudUpload.waiting
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    let model = app.model
    app.iCloud.setUpload(.done)
    await app.startWithICloud()
    await model.backUpCatalog()
    await model.refreshCatalogBackupStatus()
    try #require(model.catalogBackupStatus?.iCloud.upload == .done)
    let copied = CatalogBackupText.lastBackup(CatalogBackupStatus(folder: nil, lastBackup: backupTime), now: backupTime)
    let uploaded = "\(copied), uploaded"

    // Nothing is left to upload, so nothing looks for it.
    let window = await app.openSettings()
    await waitUntilMainThreadIsIdle()
    #expect(window.spokenNames(.staticText).contains(uploaded))
    #expect(app.uploadPauses.startedCount == 0)

    app.iCloud.setUpload(before)
    await model.backUpCatalog()
    await waitUntil { app.uploadPauses.startedCount == 1 }
    try #require(app.uploadPauses.startedCount == 1)
    let notUploaded = "\(copied), not uploaded yet"
    #expect(window.spokenNames(.staticText).contains(notUploaded))
    var asks = app.iCloud.askCount
    app.uploadPauses.end()
    await waitUntil { app.uploadPauses.startedCount == 2 }
    #expect(app.iCloud.askCount == asks + 1)
    #expect(window.spokenNames(.staticText).contains(notUploaded))

    app.iCloud.setUpload(.done)
    app.uploadPauses.end()
    await waitUntil { window.spokenNames(.staticText).contains(uploaded) }
    #expect(window.spokenNames(.staticText).first?.hasPrefix("Backed up today at ") == true)
    await waitUntilMainThreadIsIdle()
    #expect(app.uploadPauses.startedCount == 2, "there is nothing more to look for")

    // The next copy waits, and I close the settings.
    app.iCloud.setUpload(before)
    await model.backUpCatalog()
    await waitUntil { app.uploadPauses.startedCount == 3 }
    window.close()
    await waitUntilMainThreadIsIdle()
    asks = app.iCloud.askCount
    app.uploadPauses.end()
    await waitUntilMainThreadIsIdle()
    // Whoever still looked would have been first.
    await model.refreshCatalogBackupStatus()
    #expect(app.iCloud.askCount == asks + 1)
    #expect(app.uploadPauses.startedCount == 3)

    let settings = await app.openSettings()
    defer { settings.close() }
    await waitUntil { app.uploadPauses.startedCount == 4 }
    #expect(app.uploadPauses.startedCount == 4, "it goes on in the next window")
}

/// macOS may need days for these, so the usual refresh every few minutes is enough.
@MainActor
@Test(.timeLimit(.minutes(10)), arguments: [ICloudUpload.iCloudFull, .failed])
func settingsDoNotKeepLookingWhileAnUploadHasAProblem(problem: ICloudUpload) async throws {
    let app = try BackupApp(hasFolder: false)
    defer { app.remove() }
    let model = app.model
    app.iCloud.setUpload(.waiting)
    await app.startWithICloud()
    await model.backUpCatalog()
    let window = await app.openSettings()
    defer { window.close() }
    await waitUntil { app.uploadPauses.startedCount == 1 }

    app.iCloud.setUpload(problem)
    app.uploadPauses.end()
    await waitUntil { model.catalogBackupStatus?.iCloud.upload == problem }
    await waitUntilMainThreadIsIdle()
    #expect(app.uploadPauses.startedCount == 1)

    // Once macOS tries again, it can be done soon.
    app.iCloud.setUpload(.waiting)
    await model.refreshCatalogBackupStatus()
    await waitUntil { app.uploadPauses.startedCount == 2 }
}

/// Then no place is even tried.
@MainActor
@Test func backUpNowSaysThatTheCatalogCannotBeRead() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    let model = app.model
    await app.startWithICloud()
    #expect(model.catalogBackupNotice == nil)
    var catalog: OpaquePointer?
    let path = app.directory.appendingPathComponent("Chidori/catalog.sqlite").path
    try #require(sqlite3_open(path, &catalog) == SQLITE_OK)
    defer { sqlite3_close(catalog) }
    try #require(sqlite3_exec(catalog, "UPDATE folders SET display_path = '../x'", nil, nil, nil) == SQLITE_OK)

    let news = await model.backUpCatalogNow()

    let reason = "The catalog couldn't be copied on this Mac."
    #expect(news?.contains(reason) == true)
    #expect(model.catalogBackupNotice?.contains(reason) == true)
    #expect(app.files.callCount == 0)
}

/// macOS can take long to say what is uploaded.
@MainActor
@Test(.timeLimit(.minutes(10)))
func aSlowAnswerFromICloudDriveBringsBackNoOlderStatus() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    defer { app.letGo() }
    let model = app.model
    await app.startWithICloud()
    app.iCloud.hold()
    let asking = Task { await model.refreshCatalogBackupStatus() }
    await waitUntil { app.iCloud.isWaiting }

    await model.setBacksUpToFolder(false)
    app.iCloud.letGo()
    await asking.value

    #expect(model.catalogBackupStatus?.isFolderOn == false)
}
#endif
