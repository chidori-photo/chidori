#if DEBUG
// Scenarios: features/app/quitting.feature (@ui), and quitting in features/app/event-log.feature
import AppKit
import SQLite3
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Asks the app to quit as macOS does, but the test process goes on.
@MainActor
private final class Quitting {
    private let delegate = LibraryAppDelegate()
    private let atTheEnd: () -> Void
    /// More than one would be a mistake: the app is gone after the first.
    private(set) var quitCount = 0
    /// How often it stayed open after all.
    private(set) var refusalCount = 0
    /// How often it brought its window to the front, after macOS knew that it stays open.
    private(set) var shownWindowCount = 0

    /// - Parameter atTheEnd: Called at the moment when the app would be gone. Whatever isn't
    ///   in the catalog by then is lost.
    init(_ model: AppModel?, eventLog: AppEventLog? = nil, atTheEnd: @escaping () -> Void = {}) {
        self.atTheEnd = atTheEnd
        delegate.model = model
        delegate.eventLog = eventLog
        delegate.reply = { [weak self] mayQuit in
            if mayQuit { self?.quit() } else { self?.refusalCount += 1 }
        }
        delegate.showWindow = { [weak self] in
            guard let self else { return }
            #expect(refusalCount == shownWindowCount + 1)
            shownWindowCount += 1
        }
    }

    func ask() -> NSApplication.TerminateReply {
        let answer = delegate.applicationShouldTerminate(.shared)
        if answer == .terminateNow { quit() }
        return answer
    }

    func waitUntilItQuits() async {
        await waitForAnswer()
        #expect((quitCount, refusalCount, shownWindowCount) == (1, 0, 0))
    }

    /// It does so only once: the next time it quits at once.
    func waitUntilItStaysOpen() async {
        await waitForAnswer()
        #expect((quitCount, refusalCount, shownWindowCount) == (0, 1, 1))
    }

    private func waitForAnswer() async {
        await waitUntil { self.quitCount + self.refusalCount > 0 }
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
            _ = try? await model.makeChange(using: environment) { try $0.setColorLabels([item], label: .purple) }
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
    @Test func theLogSaysLastThatChidoriWasQuit() async throws {
        let store = FakeEventLogStore()
        // Longer than any test may take: it has to be saved, and not be given up.
        let log = AppEventLog(
            log: EventLog(clock: FakeClock(), failed: { _ in }, openStore: { _ in store }), longestWait: .seconds(600))
        log.didOpen(version: "0.3.0")
        var kinds: [String] = []
        let quitting = Quitting(nil, eventLog: log) { kinds = store.events.map(\.kind) }
        #expect(quitting.ask() == .terminateNow)
        #expect(kinds == ["chidori.opened", "chidori.quit"])
        #expect(store.events.first?.contents == #"{"catalog":\#(AppEnvironment.catalogNumber),"version":"0.3.0"}"#)
    }

    /// If quitting waited for it, the log would go on after a while, so that this test fails and doesn't hang.
    @Test func aLogThatHangsDoesNotKeepTheAppNorAChange() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let store = FakeEventLogStore()
        store.hang()
        let helper = Task.detached {
            try? await Task.sleep(for: .seconds(20))
            store.goOn()
        }
        defer { helper.cancel() }
        let log = AppEventLog(
            log: EventLog(clock: FakeClock(), failed: { _ in }, openStore: { _ in store }),
            longestWait: .milliseconds(10))
        log.didOpen(version: nil)
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(browser.model, eventLog: log) { labels = browser.savedLabels([photos[0]]) }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
        #expect(labels == [.purple])
        #expect(store.events.isEmpty)
    }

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

    /// Checking the copy for a backup can take a while, and so can a check after a launch.
    @Test(arguments: [false, true])
    func quittingDoesNotWaitForACheckOfTheCatalog(isInBackup: Bool) async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let app = try BackupApp(copier: DamagedCatalogCopier(
            gate: isInBackup ? nil : gate, copyGate: isInBackup ? gate : nil))
        defer { app.remove() }
        await app.model.start()
        let check = try #require(app.model.catalogCheck)
        let backup = isInBackup ? Task { _ = await app.model.backUpCatalog() } : check
        await waitUntil { gate.isBlocking }
        #expect(app.model.isBackingUpCatalog == isInBackup)

        #expect(Quitting(app.model).ask() == .terminateNow)
        #expect(gate.isBlocking)
        gate.open()
        await backup.value
        await check.value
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

    @Test func aWaitingChangeThatFailsKeepsTheAppOpenOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        try browser.makeLabelsFail(of: photos[0])
        let gate = AppTestGate()
        defer { gate.open() }
        browser.choose(.red, for: photos[0])
        browser.model.afterEarlierChanges { _ in await gate.wait() }
        let quitting = Quitting(browser.model)
        #expect(quitting.ask() == .terminateLater)
        await waitUntil { browser.model.labelError == .failed }
        // The next label takes the message of an earlier one away otherwise.
        browser.choose(.green, for: photos[1])
        try #require(browser.model.labelError == nil)
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(browser.model.labelError == .failed)
        #expect(browser.savedLabels(photos) == [nil, .green, nil, nil])

        // Ordinary use goes on as before.
        browser.model.selectItem(photos[1])
        await browser.model.setSelectedItemLabel(.blue)
        #expect(browser.model.labelError == nil)
        #expect(quitting.ask() == .terminateNow)
    }

    @Test func theNextChangesAfterStayingOpenAreWaitedForAgain() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        try browser.makeLabelsFail(of: photos[0])
        let quitting = Quitting(browser.model)
        browser.choose(.red, for: photos[0])
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItStaysOpen()

        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[1], after: gate)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await waitUntil { quitting.quitCount + quitting.refusalCount > 1 }
        #expect((quitting.quitCount, quitting.refusalCount) == (1, 1), "the failure from before doesn't count again")
        #expect(browser.savedLabels(photos) == [nil, .purple, nil, nil])
    }

    /// `waits` says what else has to be saved when I quit.
    @Test(arguments: ["a photo", "a folder", "what waited behind the failure"])
    func aFailureThatIKnowOfDoesNotKeepTheAppOpen(waits: String) async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        try browser.makeLabelsFail(of: photos[0])
        let gate = AppTestGate()
        defer { gate.open() }
        browser.choose(.red, for: photos[0])
        if waits == "what waited behind the failure" {
            var hasStarted = false
            model.afterEarlierChanges { _ in
                hasStarted = true
                await gate.wait()
            }
            await waitUntil { hasStarted }
        } else {
            await model.newestChange?.value
            // Refused before it had to wait, so no change was running.
            model.noteThatNothingChanged()
        }
        try #require(model.labelError == .failed)
        let quitting = Quitting(model)
        if waits == "a photo" {
            browser.choose(.green, for: photos[1])
        } else if waits == "a folder" {
            Task.immediate { await model.setFolderLabel(.green, for: [browser.other.id]) }
        }
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItQuits()
    }

    @Test func anUndoThatFailsKeepsTheAppOpenOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(photos[0])
        await model.setSelectedItemLabel(.red)
        try browser.makeLabelsFail(of: photos[0])
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        model.takeBack(.undo)
        browser.choose(.green, for: photos[1])
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(model.undoReport?.text == UndoText.failure(.setLabel(.red), .undo, CatalogError.storageFailure, labels: .colors))
        #expect(browser.savedLabels(photos) == [.red, .green, nil, nil])
        #expect(quitting.ask() == .terminateNow)
    }

    /// I know that the label failed, but not that ⌘Z did nothing because of it.
    @Test func anUndoThatIsRefusedKeepsTheAppOpenOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        try browser.makeLabelsFail(of: photos[0])
        let gate = AppTestGate()
        defer { gate.open() }
        browser.choose(.red, for: photos[0])
        model.afterEarlierChanges { _ in await gate.wait() }
        model.takeBack(.undo)
        await waitUntil { model.labelError == .failed }
        await model.leaveTurns()
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(model.undoReport?.text == UndoText.nothingDone(.undo))
        #expect(quitting.ask() == .terminateNow)
    }

    /// Choosing the keyword for ⇧K takes the message away otherwise.
    @Test(arguments: [false, true])
    func aRefusedKeywordIsStillNamedAfterAnotherChange(isRefusedAgain: Bool) async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        browser.type("Rome", for: photos[0])
        let boats = try #require(try KeywordPath.list(in: "Boats").first)
        model.afterEarlierChanges { $0.chooseKeyword(.new(boats, inside: nil)) }
        if isRefusedAgain { browser.type("Paris", for: photos[1]) }
        try browser.move(photos[0], to: browser.day)
        try browser.move(photos[1], to: browser.day)
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(model.keywordError == .notChanged(added: isRefusedAgain ? ["Rome", "Paris"] : ["Rome"], removed: [], .itemMoved))
        #expect(quitting.ask() == .terminateNow)
    }

    /// After a refusal the window loads the library again, which can take seconds with a
    /// slow NAS. Here it doesn't end before the app answers. The message comes only after the
    /// load, so I don't know of the refusal yet, also if it was refused before I quit.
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
        let quitting = Quitting(model)
        if isLoading {
            start.open()
            await waitUntil { load.didEnter }
            #expect(quitting.ask() == .terminateLater)
        } else {
            #expect(quitting.ask() == .terminateLater)
            start.open()
        }
        await quitting.waitUntilItStaysOpen()
        if refused == "label" {
            #expect(model.labelError == .itemMoved)
        } else {
            #expect(model.keywordError == .notChanged(added: ["Rome"], removed: [], .itemMoved))
        }
        #expect(browser.savedLabels(photos) == [nil, .purple, nil, nil])
        #expect(quitting.ask() == .terminateNow)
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
        await quitting.waitUntilItStaysOpen()
        #expect(model.keywordError == .notAdded(["Family"], .cantGetKeywords))
        load.release()
        await waitUntil { model.endedLoadGeneration == model.loadGeneration }
    }

    /// Which photos fit the filter is only looked for once the change is saved.
    @Test func quittingDoesNotWaitForTheFilter() async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let (rome, photos) = try await filterByRome([3, 6], in: browser)
        let probe = try #require(model.probeFilter())
        let gate = AppTestGate()
        defer { gate.open() }
        probe.holdNextSearch(with: gate)
        browser.comparison.wait = { _ in }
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

    @Test func aFoldersLabelThatFailsKeepsTheAppOpenOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        // No folder has this ID.
        let failures = model.failedChangeCount
        Task.immediate { await model.setFolderLabel(.red, for: [-1]) }
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItStaysOpen()
        #expect(model.failedChangeCount == failures + 1, "⌘Z is about the folder, so it is refused because of this")
        #expect(quitting.ask() == .terminateNow)
        #expect(model.folderLabelError == .notFound)
        #expect(browser.savedLabels(photos) == [nil, nil, nil, nil])
    }

    @Test func aFoldersLabelThatFailsIsToldAlsoIfTheNextOneIsSaved() async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        Task.immediate { await model.setFolderLabel(.red, for: [-1]) }
        let next = Task.immediate { await model.setFolderLabel(.red, for: [browser.other.id]) }
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(await next.value == 1)
        #expect(model.folderLabelError == .notFound)
    }

    /// The first folder has the label, so ⌘Z is about that. But the message about the other one has to be read.
    @Test func aLabelForSomeOfSeveralFoldersKeepsTheAppOpen() async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        let quitting = Quitting(model)
        let labeling = Task.immediate { await model.setFolderLabel(.red, for: [browser.other.id, -1]) }
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItStaysOpen()
        #expect(await labeling.value == 1)
        #expect(model.folderLabelError == .notFound)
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

    @Test func aLabelForManyPhotosCountsFromTheMomentIConfirmIt() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        // Of the second photo the window has no details, so it asks first.
        let unseen = browser.shown[9]
        model.selection = MediaSelection([photos[1], unseen], activeID: photos[1])
        await model.chooseSelectedItemLabel(.red)
        let window = OffscreenWindow(ConfirmLabelButton(model: model, label: try #require(model.labelToConfirm)))
        defer { window.close() }
        try #require(window.pressButton("Set Color Label"))
        var labels: [ChidoriDomain.Label?] = []
        let quitting = Quitting(model) { labels = browser.savedLabels([photos[1], unseen]) }
        #expect(quitting.ask() == .terminateLater)
        await quitting.waitUntilItQuits()
        #expect(labels == [.red, .red])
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

    @Test func aKeywordThatNeedsAnAnswerKeepsTheAppOpenOnce() async throws {
        let (browser, photos) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        model.selectItem(photos[1])
        await model.addKeywords("Rome")
        let gate = AppTestGate()
        defer { gate.open() }
        try browser.labelLate(photos[0], after: gate)
        // Of the second photo the window has no details, so it asks before it takes one away.
        let unseen = browser.shown[9]
        model.selection = MediaSelection([photos[1], unseen], activeID: photos[1])
        model.changeSelectedKeyword(.remove(try model.keywordID("Rome")))
        let quitting = Quitting(model)
        #expect(quitting.ask() == .terminateLater)
        gate.open()
        await quitting.waitUntilItStaysOpen()
        #expect(model.keywordsToConfirm != nil)
        #expect(try model.savedKeywords(ofItem: photos[1]) == ["Rome"])
        #expect(quitting.ask() == .terminateNow)
    }

    /// Until the photos of a refused change are read again, a click would get through
    /// (`canChangePhotos`).
    @Test(arguments: [false, true])
    func readingRefusedPhotosAgainStartsAtOnce(isQuitting: Bool) async throws {
        let (browser, _) = try await ShuffledBrowser.opened()
        defer { browser.remove() }
        let model = browser.model
        _ = try await filterByRome([3, 6], in: browser)
        if isQuitting { model.quitting = .init(failuresBefore: 0) }
        let photos = model.photosToChange
        let reading = Task.immediate {
            await model.unlessQuitting { await $0.readRefusedItems(photos, known: [], using: browser.environment) }
        }
        #expect(!model.canChangePhotos)
        await reading.value
        await waitUntil { model.canChangePhotos }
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
    /// SwiftUI has canceled the tasks that belong to the window by then.
    @Test func quittingWithoutTheWindowSavesWaitingChangesAndThePlace() async throws {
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
        app.closeForGood()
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
