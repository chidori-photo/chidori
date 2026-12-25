#if DEBUG
// Scenarios: features/app/quitting.feature (@ui)
import AppKit
import SQLite3
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Asks the app to quit as macOS does, but the test process goes on.
@MainActor
private final class Quitting {
    private let delegate = LibraryAppDelegate()
    private let atTheEnd: () -> Void
    /// More than one would be a mistake: the app is gone after the first.
    private(set) var quitCount = 0

    /// - Parameter atTheEnd: Called at the moment when the app would be gone. Whatever isn't
    ///   in the catalog by then is lost.
    init(_ model: AppModel?, atTheEnd: @escaping () -> Void = {}) {
        self.atTheEnd = atTheEnd
        delegate.model = model
        delegate.reply = { [weak self] mayQuit in
            #expect(mayQuit)
            self?.quit()
        }
    }

    func ask() -> NSApplication.TerminateReply {
        let answer = delegate.applicationShouldTerminate(.shared)
        if answer == .terminateNow { quit() }
        return answer
    }

    func waitUntilItQuits() async {
        await waitUntil { self.quitCount > 0 }
    }

    private func quit() {
        quitCount += 1
        (delegate as any NSApplicationDelegate).applicationWillTerminate?(
            Notification(name: NSApplication.willTerminateNotification))
        atTheEnd()
    }
}

@MainActor
private extension ShuffledBrowser {
    /// Trip in the order of its names, with the details of its first photos.
    static func opened() async throws -> (browser: ShuffledBrowser, photos: [Int64]) {
        let browser = try await ShuffledBrowser(order: .filename)
        let photos = Array(browser.shown.prefix(4))
        browser.model.loadItemsIfNeeded(ids: photos)
        await waitUntil { photos.allSatisfy { browser.model.folderContents?.loadedItems[$0] != nil } }
        return (browser, photos)
    }

    /// Gives a photo a purple label, but only once the gate is open. What the user does
    /// meanwhile has to wait.
    func labelLate(_ photo: Int64, after gate: AppTestGate) throws {
        let (environment, item) = (environment, try item(photo))
        model.afterEarlierChanges { model in
            await gate.wait()
            _ = try? await model.changePhotos(using: environment) { try $0.setColorLabels([item], label: .purple) }
        }
    }

    /// Chooses a label as the menu does.
    func choose(_ label: ChidoriDomain.Label?, for photo: Int64) {
        let model = model
        model.selectItem(photo)
        Task.immediate { await model.chooseSelectedItemLabel(label) }
    }

    /// Types keywords for a photo and presses Return.
    func type(_ keywords: String, for photo: Int64) {
        model.selectItem(photo)
        model.keywordEntry.text = keywords
        model.takeKeywordText()
    }

    func savedLabels(_ photos: [Int64]) -> [ChidoriDomain.Label?] {
        photos.map { try? item($0).colorLabel }
    }

    func makeLabelsFail(of photo: Int64) throws {
        var database: OpaquePointer?
        let path = directory.appendingPathComponent("Chidori/catalog.sqlite").path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(database, """
            CREATE TRIGGER test_failure BEFORE UPDATE OF color_label ON media_items
            WHEN OLD.id = \(photo) BEGIN SELECT RAISE(ABORT, 'test'); END
            """, nil, nil, nil) == SQLITE_OK)
    }
}

@MainActor
@Suite struct QuittingTests {
    @Test func labelsAndKeywordsThatWaitAreSavedBeforeTheAppQuits() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        browser.type("Rome", for: photos[1])
        browser.choose(.red, for: photos[2])

        var labels: [ChidoriDomain.Label?] = []
        var keywords: [String]?
        let quitting = Quitting(browser.model) {
            labels = browser.savedLabels(photos)
            keywords = try? browser.model.savedKeywords(ofItem: photos[1])
        }
        #expect(quitting.ask() == .terminateLater)
        await browser.model.leaveTurns()
        #expect(quitting.quitCount == 0, "the first change isn't saved yet")
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(labels == [.purple, nil, .red, nil])
        #expect(keywords == ["Rome"])
        #expect(quitting.quitCount == 1)
    }

    @Test func withoutAWaitingChangeTheAppQuitsAtOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        browser.model.selectItem(photos[0])
        await browser.model.setSelectedItemLabel(.red)
        await browser.model.setFolderLabel(.green, for: [browser.other.id])
        #expect(Quitting(browser.model).ask() == .terminateNow)
    }

    /// `hasOpened` is false while the catalog is still being opened.
    @Test(arguments: [false, true])
    func withoutALibraryTheAppQuitsAtOnce(hasOpened: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"), fileSystem: FakeFileSystem([:]))
        let gate = AppTestGate()
        defer { gate.open() }
        let model = AppModel(openEnvironment: {
            if !hasOpened { gate.blockUntilOpen() }
            return environment
        }, scheduledRescansEnabled: false)
        let start = Task { await model.start() }
        if hasOpened {
            await start.value
            guard case .noRootFolder = model.libraryState else {
                Issue.record("there is a library")
                return
            }
        } else {
            await waitUntil { model.hasStarted }
        }
        #expect(Quitting(model).ask() == .terminateNow)
        gate.open()
        await start.value
    }

    @Test func undoAndRedoThatWaitAreDoneInTheirOrder() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        browser.type("Rome", for: photos[1])
        browser.model.takeBack(.undo)
        browser.model.takeBack(.redo)
        browser.choose(.red, for: photos[2])
        browser.model.takeBack(.undo)

        var labels: [ChidoriDomain.Label?] = []
        var keywords: [String]?
        let quitting = Quitting(browser.model) {
            labels = browser.savedLabels(photos)
            keywords = try? browser.model.savedKeywords(ofItem: photos[1])
        }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(labels == [.purple, nil, nil, nil])
        #expect(keywords == ["Rome"])
        #expect(browser.model.undoState.redo == .setLabel(.red), "the last undo was done, not left out")
    }

    @Test func aChangeAfterChoosingToQuitIsSavedToo() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(browser.model) { labels = browser.savedLabels(photos) }
        #expect(quitting.ask() == .terminateLater)
        await browser.model.leaveTurns()
        browser.choose(.red, for: photos[1])
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(labels == [.purple, .red, nil, nil])
    }

    @Test func aChangeThatFailsDoesNotKeepTheAppFromQuitting() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        try browser.makeLabelsFail(of: photos[0])
        let gate = AppTestGate()
        defer { gate.open() }
        browser.model.afterEarlierChanges { _ in await gate.wait() }
        browser.choose(.red, for: photos[0])
        try browser.labelLate(photos[1], after: gate)
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(browser.model) { labels = browser.savedLabels(photos) }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(browser.model.labelError == .failed)
        #expect(labels == [nil, .purple, nil, nil])
    }

    /// After a refusal the window loads the library again, which can take seconds with a
    /// slow NAS. Here it doesn't end before the app quits.
    @Test(arguments: ["label", "keyword"], [false, true])
    func quittingDoesNotWaitForTheLibraryAfterARefusedChange(refused: String, isLoading: Bool) async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let start = AppTestGate()
        let load = ReadGate()
        defer {
            start.open()
            load.release()
        }
        model.afterEarlierChanges { _ in await start.wait() }
        model.environment?.getLibraryFolders = GetLibraryFolders(store: browser.store)
        browser.store.afterNextFolderListRead { load.pass() }
        try browser.move(photos[0], to: browser.day)
        if refused == "label" {
            browser.choose(.red, for: photos[0])
        } else {
            browser.type("Rome", for: photos[0])
        }
        // Waits behind the refused one.
        try browser.labelLate(photos[1], after: start)
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(model) { labels = browser.savedLabels(photos) }
        if isLoading {
            start.open()
            await waitUntil { load.didEnter }
            #expect(quitting.ask() == .terminateLater)
        } else {
            #expect(quitting.ask() == .terminateLater)
            start.open()
        }
        await quitting.waitUntilItQuits()
        #expect(labels == [nil, .purple, nil, nil])
        await waitUntil { load.didEnter }
        load.release()
        await waitUntil { model.endedLoadGeneration == model.loadGeneration }
    }

    /// The same if the catalog says that none of the files can get a keyword.
    @Test func quittingDoesNotWaitForTheLibraryAfterAKeywordForAnUnsupportedFile() async throws {
        let (model, _) = try makeKeywordModel()
        let probe = BrowserReadProbe(base: try #require(model.environment).catalogStore)
        model.environment?.getLibraryFolders = GetLibraryFolders(store: probe)
        let load = ReadGate()
        defer { load.release() }
        probe.afterNextFolderListRead { load.pass() }
        await model.readKeywordTree()
        try model.select(["notes.xyz"])
        model.changeSelectedKeyword(.add([.existing(try model.keywordID("Family"))]))
        await waitUntil { load.didEnter }
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItQuits()
        #expect(model.keywordError == .notAdded(["Family"], .cantGetKeywords))
        load.release()
        await waitUntil { model.endedLoadGeneration == model.loadGeneration }
    }

    /// With a filter, a change ends only once the photos that fit it are found.
    @Test func quittingDoesNotWaitForTheFilter() async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let (rome, photos) = try await filterByRome([3, 6], in: browser)
        let probe = try #require(model.probeFilter())
        let gate = AppTestGate()
        defer { gate.open() }
        probe.holdNextSearch(with: gate)
        model.changeSelectedKeyword(.remove(rome))
        await waitUntil { probe.searches.count == 1 }
        model.takeBack(.undo)
        var keywords: [String]?
        let quitting = Quitting(model) { keywords = try? model.savedKeywords(ofItem: photos[0]) }
        #expect(try model.savedKeywords(ofItem: photos[0]) == [])
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItQuits()
        #expect(keywords == ["Rome"])
        gate.open()
        await model.waitForFilter()
    }

    /// It isn't among the changes that wait for each other.
    @Test func aFoldersLabelIsSavedBeforeTheAppQuits() async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        var label: ChidoriDomain.Label?
        let quitting = Quitting(model) {
            label = (try? browser.environment.catalogStore.folder(id: browser.other.id))?.colorLabel
        }
        // No other task has a turn between these two, so the label can't be known to be saved.
        let labeling = Task.immediate { await model.setFolderLabel(.red, for: [browser.other.id]) }
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItQuits()
        #expect(label == .red)
        #expect(await labeling.value == 1)
    }

    /// I can press ⌘Q before any task has had a turn.
    @Test(arguments: ["the folder tree", "the menu bar"])
    func aFoldersLabelCountsFromTheMomentIChooseIt(menu: String) async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        if menu == "the menu bar" {
            let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
            menu.update()
            let labels = try #require(menu.items.lazy.compactMap(\.submenu).first)
            labels.update()
            labels.performActionForItem(at: try #require(labels.items.firstIndex { $0.title.contains("Red") }))
        } else {
            let labels = try #require(model.folderMenu(for: [browser.trip.id]).first { !$0.submenu.isEmpty })
            try #require(labels.submenu.first { $0.title.contains("Red") }).action()
        }
        var label: ChidoriDomain.Label?
        let quitting = Quitting(model) {
            label = (try? browser.environment.catalogStore.folder(id: browser.trip.id))?.colorLabel
        }
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItQuits()
        #expect(label == .red)
    }

    @Test func textThatIsNotAddedDoesNotHoldUpQuitting() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let rome = try browser.add("Rome", to: [photos[0]])
        await model.readKeywordTree()
        model.selectItem(photos[1])
        model.keywordEntry.text = "Boats"
        model.startRenamingKeyword(rome)
        try #require(model.keywordList.renamedID == rome)
        model.keywordList.newName = "Roma"
        #expect(Quitting(model).ask() == .terminateNow)
        await model.leaveTurns()
        #expect(try model.savedKeywords(ofItem: photos[1]) == [])
        #expect(try model.savedKeywords(ofItem: photos[0]) == ["Rome"])
    }

    @Test func aKeywordThatNeedsAnAnswerDoesNotKeepTheAppFromQuitting() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        // Of the second photo the window has no details, so it asks first.
        let unseen = browser.shown[9]
        model.selection = MediaSelection([photos[1], unseen], activeID: photos[1])
        model.keywordEntry.text = "Rome"
        model.takeKeywordText()
        var keywords: [String]?
        let quitting = Quitting(model) { keywords = try? model.savedKeywords(ofItem: photos[1]) }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(model.keywordsToConfirm != nil)
        #expect(keywords == [])
    }

    @Test func quittingTwiceStillSavesFirstAndQuitsOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(browser.model) { labels = browser.savedLabels(photos) }
        #expect(quitting.ask() == .terminateLater)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        await browser.model.leaveTurns()
        #expect(quitting.quitCount == 1)
        #expect(labels == [.purple, nil, nil, nil])
    }

    @Test func thePlaceIsSavedAsItIsWhenTheAppQuits() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let environment = browser.environment
        let store = BrowserStateStore.ephemeral()
        // It would save the place by itself after an hour.
        let model = AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: false, sortPreferenceStore: browser.sortStore,
            browserStateStore: store, browserStateSaveDelay: .seconds(3_600))
        await model.start()
        await model.selectFolder(browser.trip.id)
        model.selectItem(photos[1])
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges {
            await gate.wait()
            $0.selectItem(photos[2])
        }
        var place: PersistedBrowserState?
        let quitting = Quitting(model) { place = store.load() }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(place?.selectedItemID == photos[2])
        #expect(place?.folderID == browser.trip.id)
    }
}

extension WindowTests {
    /// macOS asks to quit once the only window is closed. By then SwiftUI has canceled the
    /// tasks that belong to the window.
    @Test func closingTheWindowKeepsWaitingChangesUntilTheAppQuits() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let app = await HostedApp(browser.model, size: HostedApp.smallest)
        try app.scrollGrid(to: 60)
        await app.settle()
        let scrolled = try #require(browser.model.browserScrollAnchors[.grid])
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        browser.type("Rome", for: photos[1])
        browser.choose(.red, for: photos[2])
        app.close()
        // SwiftUI's own window lets go of its views when it closes.
        app.window.contentView = nil
        await waitUntilMainThreadIsIdle()

        var labels: [ChidoriDomain.Label?] = []
        var keywords: [String]?
        var place: PersistedBrowserState?
        let quitting = Quitting(browser.model) {
            labels = browser.savedLabels(photos)
            keywords = try? browser.model.savedKeywords(ofItem: photos[1])
            place = browser.stateStore.load()
        }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(labels == [.purple, nil, .red, nil])
        #expect(keywords == ["Rome"])
        #expect(place?.selectedItemID == photos[2])
        #expect(place?.gridScroll?.itemID == scrolled.itemID)
        #expect(place?.gridScroll?.offsetY == scrolled.offsetY)
    }
}
#endif
