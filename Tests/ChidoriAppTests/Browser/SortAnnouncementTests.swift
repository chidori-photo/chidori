// Scenario: VoiceOver says the new order in features/browsing/sort-order.feature, and how a
// slow shuffle ended in features/browsing/random-order.feature.
#if DEBUG
import Testing
import ChidoriDomain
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
        await model.setFolderSortOrder(.dateModified)
        #expect(await announcements.said(in: app) == ["Sorted by date modified"])
        // Nothing changes.
        await model.setFolderSortOrder(.dateModified)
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
        #expect(await announcements.said(in: app) == ["Problem: \(AppModel.SortActionError.notChanged(.sorting).userMessage)"])
    }

    enum SlowShuffleEnd: CaseIterable {
        case finishes, isCanceled, fails, isReplacedByTheOrderBefore, isReplacedByAnotherOrder

        @MainActor var announcement: String {
            switch self {
            case .finishes: "New random order"
            case .isCanceled, .isReplacedByTheOrderBefore: "Shuffling has ended."
            case .fails: "Problem: \(AppModel.SortActionError.notChanged(.shuffling).userMessage)"
            case .isReplacedByAnotherOrder: "Sorted by capture date"
            }
        }
    }

    @Test(arguments: SlowShuffleEnd.allCases)
    func voiceOverSaysHowASlowShuffleEnds(end: SlowShuffleEnd) async throws {
        let browser = try await ShuffledBrowser(order: .filename, progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        browser.catalog.hold(orders: true)
        let shuffle = Task { await model.setFolderSortOrder(.random) }
        await waitUntil { model.orderProgress == .shuffling && browser.catalog.isHolding }
        #expect(await announcements.said(in: app) == [OrderProgress.shuffling.text])
        // The order that replaces it isn't slow, however busy the Mac is.
        model.orderProgressDelay = .seconds(3_600)
        switch end {
        case .finishes: browser.catalog.release()
        case .isCanceled: await model.cancelOrder()
        case .fails:
            browser.catalog.setOrderFailure(CatalogError.storageFailure)
            browser.catalog.release()
        case .isReplacedByTheOrderBefore: await model.setFolderSortOrder(.filename)
        case .isReplacedByAnotherOrder: await model.setFolderSortOrder(.captureDate)
        }
        await shuffle.value
        #expect(await announcements.said(in: app) == [end.announcement])
    }

    /// VoiceOver hasn't said yet that the photos are being shuffled.
    @Test func voiceOverSaysNothingAboutAShuffleThatIsGivenUpAtOnce() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        for isCanceled in [true, false] {
            browser.catalog.hold(orders: true)
            let shuffle = Task { await model.setFolderSortOrder(.random) }
            await waitUntil { browser.catalog.isHolding }
            if isCanceled {
                await model.cancelOrder()
            } else {
                await model.setFolderSortOrder(.filename)
            }
            await shuffle.value
            #expect(await announcements.said(in: app) == [])
        }
    }

    /// The user only opened the folder, so its order isn't news, but the wait is over.
    @Test func voiceOverSaysThatAShuffledFolderIsOpen() async throws {
        let browser = try await ShuffledBrowser(progressDelay: .milliseconds(1))
        defer { browser.remove() }
        let model = browser.model
        let app = await HostedApp(model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)

        browser.catalog.hold(orders: true)
        let opening = Task { await model.selectFolder(browser.other.id) }
        await waitUntil { model.orderProgress == .shuffling && browser.catalog.isHolding }
        #expect(await announcements.said(in: app) == [OrderProgress.shuffling.text])
        browser.catalog.release()
        await opening.value
        #expect(await announcements.said(in: app) == ["Other is open."])
    }
}
#endif
