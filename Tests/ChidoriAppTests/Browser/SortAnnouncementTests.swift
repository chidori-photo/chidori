// Scenario: VoiceOver says the new order in features/browsing/sort-order.feature.
#if DEBUG
import Testing
import ChidoriServices
@testable import ChidoriApp

extension WindowTests {
    @Test func voiceOverSaysHowThePhotosAreSortedNow() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        await model.setFolderSortOrder(.captureDate)
        #expect(await announcements.said(in: app) == ["Sorted by capture date"])
        // Nothing changes.
        await model.setFolderSortOrder(.captureDate)
        #expect(await announcements.said(in: app) == [])
        await model.setFolderSortOrder(.random)
        #expect(await announcements.said(in: app) == ["New random order"])
        await model.reshuffleCurrentFolder()
        #expect(await announcements.said(in: app) == ["New random order"])
        await model.applyShuffleSettings(ShuffleSettingsChange(settings: model.shuffleSettings, seed: .new))
        #expect(await announcements.said(in: app) == ["New random order"])

        await model.selectFolder(browser.other.id)
        #expect(await announcements.said(in: app) == [])

        browser.pages.setItemReadsFail(true)
        await model.setFolderSortOrder(.filename)
        #expect(await announcements.said(in: app) == [AppModel.SortActionError.failed.userMessage])
    }
}
#endif
