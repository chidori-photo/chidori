// Scenario: "Choosing another sort order before the folder is there" in
// features/browsing/browser-state.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Opens chidori again in Trip, where a photo was selected and scrolled to. The read of
/// its order is held back, but the window is there already.
@MainActor
private func relaunchSlowly(_ browser: ShuffledBrowser) async throws -> (photo: Int64, launch: Task<Void, Never>) {
    let photo = try #require(browser.ids(in: browser.trip).last)
    browser.model.selectItem(photo)
    browser.model.recordScrollAnchor(
        BrowserScrollAnchor(
            itemID: photo, itemCanonicalKey: try browser.item(photo).path.canonicalKey, offsetX: 0, offsetY: 3),
        for: .grid)
    try browser.quit(progressDelay: .milliseconds(1))
    let launch = try await browser.startHeld { await $0.start() }
    let model = browser.model
    await waitUntil { model.orderProgress != nil }
    return (photo, launch)
}

/// Whether `start` has noticed that its request for the first folder was replaced: it
/// waits for the newer one, or it is done, or it wrongly opens another folder.
@MainActor
private func waitUntilLaunchNoticed(in browser: ShuffledBrowser) async {
    let model = browser.model
    await waitUntil {
        model.isRestoringBrowserState || model.isBrowserStateReady || model.selectedFolderID != browser.trip.id
    }
}

@MainActor
private func expectPlace(_ photo: Int64, in browser: ShuffledBrowser) {
    let model = browser.model
    #expect(model.folderContents?.folder.id == browser.trip.id)
    #expect(model.selectedFolderID == browser.trip.id)
    #expect(model.selectedItemID == photo)
    #expect(model.gridScrollRestore?.anchor.itemID == photo)
    #expect(model.browserError == nil)
    #expect(browser.stateStore.load()?.folderID == browser.trip.id, "the place isn't forgotten")
}

/// One after another, because a test here can keep a thread of Swift's pool waiting for each
/// read that it holds back. Too many at the same time would stop all tests.
@MainActor
@Suite(.serialized)
struct FirstFolderTests {
    @Test(arguments: [false, true])
    func anotherSortOrderChosenWhileTheFirstFolderLoadsKeepsThePlace(showsSubfolders: Bool) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: showsSubfolders)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        // The new order isn't shown yet when the launch finds out that its own is gone.
        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        browser.catalog.release()
        // If chidori opens another folder, this one's photos are never read.
        await waitUntil { gate.didEnter || model.selectedFolderID != browser.trip.id }
        await waitUntilLaunchNoticed(in: browser)
        gate.release()
        await sorting.value
        await launch.value

        #expect(model.folderSortOrder == .captureDate)
        #expect(browser.shown == (try await browser.sortedOrder(
            of: browser.trip, .captureDate, includesSubfolders: showsSubfolders)))
        expectPlace(photo, in: browser)
    }

    @Test func theLastOfSeveralSortOrdersCountsWhileTheFirstFolderLoads() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let first = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        let gate = ReadGate()
        browser.pages.afterNextItemsRead { gate.pass() }
        let second = Task.immediate { await model.setFolderSortOrder(.filename) }
        await first.value
        browser.catalog.release()
        // If chidori opens another folder, this one's photos are never read.
        await waitUntil { gate.didEnter || model.selectedFolderID != browser.trip.id }
        gate.release()
        await second.value
        await launch.value

        #expect(model.folderSortOrder == .filename)
        #expect(browser.shown == (try await browser.sortedOrder(of: browser.trip, .filename)))
        expectPlace(photo, in: browser)
    }

    /// The newer order can fail or be given up as well. The folder is shown without its
    /// subfolders then, as when the first order fails.
    @Test(arguments: [false, true])
    func thePlaceStaysIfTheNewerSortOrderDoesNotCome(fails: Bool) async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (photo, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        if fails {
            browser.catalog.setOrderFailure(UnexpectedFailure())
            browser.catalog.release()
        } else {
            await model.cancelOrder()
        }
        await sorting.value
        await launch.value

        #expect(!model.showsSubfolders)
        expectPlace(photo, in: browser)
    }

    /// Then that folder is the place to return to.
    @Test func anotherFolderChosenAfterAnotherSortOrderWins() async throws {
        let browser = try await ShuffledBrowser(showsSubfolders: true)
        defer { browser.remove() }
        let (_, launch) = try await relaunchSlowly(browser)
        let model = browser.model

        let sorting = Task.immediate { await model.setFolderSortOrder(.captureDate) }
        await waitUntilLaunchNoticed(in: browser)
        let opening = Task.immediate { await model.selectFolder(browser.other.id) }
        browser.catalog.release()
        await sorting.value
        await opening.value
        await launch.value

        #expect(model.folderContents?.folder.id == browser.other.id)
        #expect(model.selectedItemID == nil)
        #expect(model.isBrowserStateReady)
        await waitUntil { browser.stateStore.load()?.folderID == browser.other.id }
        #expect(browser.stateStore.load()?.folderID == browser.other.id)
    }
}
