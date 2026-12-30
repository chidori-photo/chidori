// Covers "Go to the folder of an entry" in features/app/find-in-event-log.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
extension WindowTests {
    /// How the path was spelled then doesn't matter, as everywhere (domain invariant D4).
    @Test(arguments: ["Library/Trip/Day", "library/TRIP/day"])
    func theFolderOfAnEntryOpensInTheWindow(path: String) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        var shownCount = 0
        #expect(model.showLoggedFolder(LoggedFolder(path: path, id: nil), showWindow: { shownCount += 1 }) == nil)
        #expect(shownCount == 1)
        await waitUntil { model.openContents?.folder?.id == browser.day.id }
        #expect(model.selectedFolderIDs == [browser.day.id])
        #expect(try browser.shown == browser.ids(in: browser.day))
    }

    /// Then only the window comes to the front, and what is selected there stays.
    @Test func aFolderThatIsOpenStaysAsItIs() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(browser.shown[3])
        let request = model.lastOrderRequest
        var shownCount = 0
        #expect(model.showLoggedFolder(LoggedFolder(path: "Library/Trip", id: nil), showWindow: { shownCount += 1 }) == nil)
        await waitUntilMainThreadIsIdle()
        #expect(shownCount == 1 && model.lastOrderRequest == request)
        #expect(model.selectedItemID == browser.shown[3])
    }

    /// The window stays where it is, and so does the open folder.
    @Test(arguments: ["Library/Trip/Night", "Library", "", "/Library/Trip", "Library/../Trip"])
    func aFolderThatIsGoneIsSaid(path: String) async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        if path == "Library" { model.folderList = FolderList(rows: Array(model.folderRows.dropFirst())) }
        let problem = model.showLoggedFolder(LoggedFolder(path: path, id: browser.day.id), showWindow: {
            Issue.record("There is nothing to see in the window")
        })
        #expect(problem == .gone(name: LoggedFolder(path: path, id: nil).name))
        await waitUntilMainThreadIsIdle()
        #expect(model.selectedSource == .folder(browser.trip.id))
    }

    @Test func withoutALibraryNoFolderIsCalledGone() {
        let model = PreviewFixtures.makeStartupFailureModel()
        let problem = model.showLoggedFolder(LoggedFolder(path: "Library/Trip", id: nil), showWindow: {})
        #expect(problem == .noLibrary)
    }

    @Test func aClosedWindowOpensWithTheFolder() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp(browser.model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.model.selectItem(browser.shown[3])
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        try #require(app.model.isWindowClosed)
        var isOpening = false
        #expect(app.model.showLoggedFolder(LoggedFolder(path: "Library/Trip/Day", id: nil), showWindow: { isOpening = true }) == nil)
        try #require(isOpening)
        await app.reopen()
        await waitUntil { app.model.openContents?.folder?.id == browser.day.id }
        await app.settle()
        #expect(try app.grid().numberOfItems(inSection: 0) == 5)
        #expect(app.model.selection.isEmpty)
    }

    /// The newest choice counts. Until its photos are there, those from before stay with their selection.
    @Test func itReplacesAFolderThatIsStillOpening() async throws {
        let browser = try await ShuffledBrowser()
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(browser.shown[3])
        let (shown, selection) = (browser.shown, model.selection)
        let opening = try await browser.startHeld { await $0.selectFolder(browser.other.id) }
        #expect(model.showLoggedFolder(LoggedFolder(path: "Library/Trip/Day", id: nil), showWindow: {}) == nil)
        await waitUntil { model.selectedSource == .folder(browser.day.id) }
        #expect(browser.shown == shown && model.selection == selection)
        browser.catalog.release()
        await opening.value
        await waitUntil { model.openContents?.folder?.id == browser.day.id }
        #expect(model.selectedFolderIDs == [browser.day.id])
        #expect(Set(browser.shown) == Set(try browser.ids(in: browser.day)))
    }
}
#endif
