// Covers how far a backup is, in features/catalog/catalog-backup.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension BackupApp {
    func start(withICloud: Bool = false) async {
        if withICloud { settings.saveICloudCopies(ICloudCopyHistory(turnedOn: Date(timeIntervalSince1970: 1_800_000_000))) }
        await model.start()
        await model.catalogCheck?.value
        await model.refreshCatalogBackupStatus()
    }

    /// Lets the settings look once more at how far the backup is.
    func letSettingsLook() async {
        let count = progressPauses.startedCount
        progressPauses.end()
        await waitUntil { progressPauses.startedCount > count }
        await waitUntilMainThreadIsIdle()
    }
}

private extension OffscreenWindow {
    var spokenProgress: String? { spokenValue(of: "Backup") }
    var hasSpinner: Bool { spokenNames(.busyIndicator).contains(CatalogBackupText.backingUp) }
}

@Test func theSettingsSayWhatABackupDoesAndAboutHowLongItStillTakes() {
    func texts(_ step: CatalogBackupStep, _ percent: Int, _ seconds: Double?) -> [String] {
        let progress = CatalogBackupProgress(step: step, percent: percent, timeLeft: seconds.map(TimeLeft.init(seconds:)))
        return [CatalogBackupText.progress(progress), CatalogBackupText.spokenProgress(progress)]
    }
    #expect(texts(.preparing, 0, nil) == ["Preparing the backup", "Preparing the backup, 0 percent"])
    #expect(texts(.sending, 42, 125)
        == ["Sending to the NAS · About 2 minutes left", "Sending to the NAS, 42 percent, About 2 minutes left"])
    #expect(texts(.sending, 2, 7_300).first == "Sending to the NAS · About 2 hours left")
    #expect(texts(.sending, 2, 3_600).first == "Sending to the NAS · About 1 hour left")
    #expect(texts(.readingBack, 80, 60).first == "Checking the backup · About 1 minute left")
    #expect(texts(.readingBack, 95, 20).first == "Checking the backup · Less than a minute left")
    #expect(texts(.copyingToICloud, 99, nil).first == "Copying to iCloud Drive")
}

@MainActor
@Test(.timeLimit(.minutes(10)))
func settingsShowHowFarABackupIsUntilItEnds() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    defer { app.files.letGo() }
    let model = app.model
    await app.start(withICloud: true)
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    await waitUntilMainThreadIsIdle()
    #expect(window.spokenProgress == nil)
    #expect(app.progressPauses.startedCount == 0, "no backup is being made")

    // Before anybody knows how far it is, chidori looks at the folder on the NAS.
    app.files.hold(.listing)
    let backup = Task { await model.backUpCatalog() }
    await waitUntil { app.files.isWaiting && app.progressPauses.startedCount > 0 }
    await waitUntilMainThreadIsIdle()
    #expect(window.spokenProgress == CatalogBackupText.backingUp)
    #expect(window.isButtonEnabled("Back Up Now") == false)
    #expect(!window.hasSpinner, "the bar shows it already")
    let height = window.contentHeight

    app.files.hold(.sending)
    await waitUntil { app.files.isWaiting }
    await app.letSettingsLook()
    let sending = try #require(window.spokenProgress)
    #expect(sending.hasPrefix("Sending to the NAS, "))
    #expect(!window.hasSpinner)
    #expect(window.contentHeight == height, "nothing jumps")

    app.files.hold(.renaming)
    await waitUntil { app.files.isWaiting }
    #expect(window.spokenProgress == sending, "nobody has looked since")
    await app.letSettingsLook()
    #expect(window.spokenProgress?.hasPrefix("Checking the backup, 9") == true)
    #expect(window.contentHeight == height)

    app.files.letGo()
    #expect(await backup.value)
    await waitUntil { window.spokenProgress == nil }
    #expect(window.isButtonEnabled("Back Up Now") == true)
    // macOS uploads the copy, and doesn't tell how far it is.
    #expect(window.spokenNames(.staticText).contains { $0.hasSuffix(", not uploaded yet") })
    let looks = app.progressPauses.startedCount
    app.progressPauses.end()
    await waitUntilMainThreadIsIdle()
    #expect(app.progressPauses.startedCount == looks)
    var shown: [CatalogBackupProgress?] = []
    await model.followBackup { shown.append($0) }
    #expect(shown == [nil], "the next backup doesn't begin with the number of this one")
}

@MainActor
@Test(.timeLimit(.minutes(10)))
func onlyOpenSettingsLookHowFarABackupIs() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    defer { app.files.letGo() }
    let model = app.model
    await app.start()
    app.files.hold(.sending)
    let backup = Task { await model.backUpCatalog() }
    await waitUntil { app.files.isWaiting }
    await waitUntilMainThreadIsIdle()
    #expect(app.progressPauses.startedCount == 0)

    // Opened in the middle, they know it at once.
    var window = OffscreenWindow(BackupSettings(model: model))
    await waitUntil { app.progressPauses.startedCount == 1 }
    await waitUntilMainThreadIsIdle()
    #expect(window.spokenProgress?.hasPrefix("Sending to the NAS, ") == true)
    #expect(app.progressPauses.startedCount == 1, "one look, and then a pause")

    window.close()
    await waitUntilMainThreadIsIdle()
    app.progressPauses.end()
    await waitUntilMainThreadIsIdle()
    #expect(app.progressPauses.startedCount == 1)

    window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    await waitUntil { app.progressPauses.startedCount == 2 }
    #expect(app.progressPauses.startedCount == 2)
    app.files.letGo()
    #expect(await backup.value)
}

/// The backup itself still ends (decision 0014), and Settings have to say so.
@MainActor
@Test(.timeLimit(.minutes(10)))
func switchingTheFolderOffLeavesTheBarWithoutANumber() async throws {
    let app = try BackupApp()
    defer { app.remove() }
    defer { app.files.letGo() }
    let model = app.model
    await app.start(withICloud: true)
    let window = OffscreenWindow(BackupSettings(model: model))
    defer { window.close() }
    app.files.hold(.sending)
    let backup = Task { await model.backUpCatalog() }
    await waitUntil { app.files.isWaiting && app.progressPauses.startedCount > 0 }
    await app.letSettingsLook()
    #expect(window.spokenProgress?.hasPrefix("Sending to the NAS, ") == true)

    await model.setBacksUpToFolder(false)
    await app.letSettingsLook()
    #expect(window.spokenProgress == CatalogBackupText.backingUp)
    #expect(!window.hasSpinner)
    #expect(window.isButtonEnabled("Back Up Now") == false)

    app.files.letGo()
    #expect(await !backup.value)
    #expect(app.backupCount() == 1)
}

extension WindowTests {
    @Test(.timeLimit(.minutes(10)))
    func voiceOverIsNotInterruptedByTheProgressOfABackup() async throws {
        let app = try BackupApp()
        defer { app.remove() }
        defer { app.files.letGo() }
        let model = app.model
        await app.start(withICloud: true)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let main = await HostedApp(model)
        defer { main.close() }
        let settings = OffscreenWindow(BackupSettings(model: model))
        defer { settings.close() }
        _ = await announcements.said(in: main)

        app.files.hold(.sending)
        try #require(settings.pressButton("Back Up Now"))
        await waitUntil { app.files.isWaiting && app.progressPauses.startedCount > 0 }
        await app.letSettingsLook()
        app.files.hold(.renaming)
        await waitUntil { app.files.isWaiting }
        await app.letSettingsLook()
        #expect(settings.spokenProgress?.hasPrefix("Checking the backup") == true)
        #expect(await announcements.said(in: main) == [])

        app.files.letGo()
        await waitUntil { !model.isBackingUpCatalog }
        #expect(await announcements.said(in: main) == [CatalogBackupText.backedUp])
    }

    /// With Reduce Motion nothing may grow, and AppKit's own bar does.
    @Test func theBarGoesFromOnePercentToTheNextWithoutMotion() async throws {
        let shown = ShownPercent()
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: BarWithPercent(shown: shown))
        window.openForSheets()
        window.displayIfNeeded()
        await waitUntilMainThreadIsIdle()
        func animations(_ layer: CALayer?) -> [String] {
            (layer?.animationKeys() ?? []) + (layer?.sublayers ?? []).flatMap(animations)
        }
        for percent in [20, 80] {
            shown.percent = percent
            await waitUntilMainThreadIsIdle()
            window.displayIfNeeded()
            #expect(animations(window.contentView?.layer) == [])
        }
    }
}

@MainActor @Observable
private final class ShownPercent {
    var percent = 10
}

private struct BarWithPercent: View {
    let shown: ShownPercent

    var body: some View {
        CatalogBackupProgressBar(progress: CatalogBackupProgress(step: .sending, percent: shown.percent))
    }
}
#endif
