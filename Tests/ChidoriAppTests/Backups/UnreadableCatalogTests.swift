// Covers features/catalog/catalog-backup.feature.
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let restoreButtons = ["Show Backups in Finder", "How to Restore"]

/// chidori with a catalog that is no longer one, and a backup from before.
@MainActor
private struct DamagedApp {
    static let content = Data(repeating: 0xAB, count: 8_192)

    let directory: URL
    let model: AppModel
    let backup: String
    var catalog: URL { directory.appendingPathComponent("Chidori/catalog.sqlite") }

    /// - Parameter error: Why the catalog can't be opened. Without one, that is tried.
    init(hasFolder: Bool = true, error: AppStartupError? = nil) throws {
        let directory = try makeTemporaryDirectory()
        self.directory = directory
        for name in ["Chidori", "backups", "icloud"] {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let file = directory.appendingPathComponent("backups")
            .appendingPathComponent(CatalogBackupName(time: time, catalogNumber: 1).fileName)
        try Data().write(to: file)
        backup = file.path
        let settings = EphemeralCatalogBackupSettingsStore()
        if hasFolder {
            settings.saveFolder(FolderLocation(
                volumeIdentity: try #require(VolumeIdentity(networkServer: "server", share: "share")),
                relativePath: try RelativePath("backups")))
            settings.saveHistory(CatalogBackupHistory(lastBackup: time))
        }
        let catalog = directory.appendingPathComponent("Chidori/catalog.sqlite")
        try Self.content.write(to: catalog)
        model = AppModel(
            openEnvironment: {
                if let error { throw error }
                return try makeTestEnvironment(databaseURL: catalog)
            },
            scheduledRescansEnabled: false,
            makeBackupsWithoutCatalog: { isDamaged in
                CatalogBackups(
                    store: nil, copier: nil, files: SystemBackupFileStore(temporaryDirectory: directory),
                    iCloud: SystemICloudCopyStore(
                        drive: directory.appendingPathComponent("icloud"), isSignedIn: { false }),
                    connection: TemporaryVolume(url: directory), settings: settings,
                    clock: FakeClock(1_800_000_100_000), isCatalogDamaged: isDamaged,
                    randomSeed: 1)
            },
            // Without the daily backup.
            catalogBackupLaunchDelay: .seconds(86_400)
        )
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

/// Their windows post to VoiceOver, and tests beside them would hear it.
extension WindowTests {
    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func aCatalogTooDamagedToOpenOffersItsBackups(hasFolder: Bool) async throws {
        let app = try DamagedApp(hasFolder: hasFolder)
        defer { app.remove() }
        let model = app.model
        await model.start()

        let status = try #require(model.catalogBackupStatus)
        let text = "Urgent: \(CatalogBackupText.startupMessage(.catalogDamaged, status))"
        #expect(text.contains("chidori made it on") == hasFolder)
        let settingsText = "Urgent: \(CatalogBackupText.damaged(status))"
        let buttons = hasFolder ? restoreButtons : ["How to Restore"]
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }
        #expect(window.spokenNames(.staticText) == ["Can't open chidori", text])
        #expect(settings.spokenNames(.staticText) == [settingsText, "Problem: \(CatalogBackupText.catalogNotOpened)"])
        #expect(window.spokenNames(.button) == buttons)
        #expect(settings.spokenNames(.button) == buttons)
        #expect(try !isBackUpNowInMenuEnabled(model))

        // Nothing was repaired, replaced or added.
        #expect(try Data(contentsOf: app.catalog) == DamagedApp.content)
        let folder = app.catalog.deletingLastPathComponent().path
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["catalog.sqlite"])

        guard hasFolder else { return }
        var shown: [String] = []
        model.showFileInFinder = { shown.append($0) }
        try #require(window.pressButton("Show Backups in Finder"))
        await waitUntil { !shown.isEmpty }
        #expect(shown == [app.backup])
    }

    /// Then a backup may help or not, and a catalog of a newer version is fine.
    @Test(.timeLimit(.minutes(5)), arguments: [
        (AppStartupError.catalogOpenFailed, true), (.catalogHasUnknownChanges, false),
        (.applicationSupportUnavailable, false),
    ])
    func aCatalogThatCannotBeOpenedIsNotCalledDamaged(error: AppStartupError, offersRestoring: Bool) async throws {
        let app = try DamagedApp(error: error)
        defer { app.remove() }
        let model = app.model
        await model.start()
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }

        let text = "Can't open chidori. \(error.userMessage)"
        #expect(window.spokenNames(.staticText) == [text])
        #expect(window.spokenNames(.button) == (offersRestoring ? restoreButtons : []))
        #expect(settings.spokenNames(.staticText) == ["Problem: \(CatalogBackupText.catalogNotOpened)"])
        #expect(settings.spokenNames(.button) == (offersRestoring ? restoreButtons : []))

        guard offersRestoring else { return }
        try FileManager.default.removeItem(atPath: app.backup)
        try #require(window.pressButton("Show Backups in Finder"))
        await waitUntil { window.spokenNames(.staticText).count > 1 }
        #expect(window.spokenNames(.staticText) == [text, "No backup was found."])
        #expect(settings.spokenNames(.staticText).last == "Problem: No backup was found.")
    }

    /// The library is in the catalog, which could be opened.
    @Test(arguments: [true, false])
    func aLibraryThatCannotBeReadOffersTheBackups(isDamaged: Bool) throws {
        let model = PreviewFixtures.makeLibraryFailureModel()
        let status = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isCatalogDamaged: isDamaged)
        model.catalogBackupStatus = status
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }

        #expect(window.spokenNames(.button) == restoreButtons)
        #expect(window.spokenNames(.staticText) == (isDamaged
            ? ["Can't load the library", "Urgent: \(CatalogBackupText.startupMessage(.catalogDamaged, status))"]
            : ["Can't load the library. \(AppStartupError.catalogReadFailed.userMessage)"]))
    }

    @Test(.timeLimit(.minutes(5))) func voiceOverSaysThatACatalogIsTooDamagedToOpen() async throws {
        let damaged = try DamagedApp()
        defer { damaged.remove() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(damaged.model)
        defer { app.close() }
        let launched = LaunchedApp(damaged.model)
        defer { launched.quit() }
        await waitUntil { damaged.model.couldNotOpenCatalog }
        let status = try #require(damaged.model.catalogBackupStatus)
        #expect(await announcements.said(in: app) == ["Urgent: \(CatalogBackupText.damaged(status))"])
    }
}
#endif
