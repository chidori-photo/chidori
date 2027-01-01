#if DEBUG
// Scenarios: features/app/closing-the-window.feature (@ui). What goes on without the window is
// also in AppDueRescanTests, AppCatalogBackupTests and QuittingTests.
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Everything that chidori adds to the menu bar, by menu.
@MainActor
private func menus(_ model: AppModel) -> [NSMenu] {
    [
        NSHostingMenu(rootView: AnyView(RepeatMenuItem(model: model))),
        NSHostingMenu(rootView: AnyView(SelectionMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(GridMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(LibraryMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(PhotoMenuItems(model: model))),
        NSHostingMenu(rootView: AnyView(KeywordMenuItems(model: model))),
    ]
}

/// The items that can be chosen now.
@MainActor
private func usableItems(_ model: AppModel) -> Set<String> {
    menus(model).reduce(into: []) { found, menu in
        found.formUnion(Set(menuTitles(menu)).subtracting(["-"]).subtracting(grayItems(menu).keys))
    }
}

/// The settings in a window that is never shown.
@MainActor
private struct SettingsWindow {
    private let window: OffscreenWindow

    init(_ model: AppModel) async {
        window = OffscreenWindow(BackupSettings(model: model))
        await waitUntilMainThreadIsIdle()
    }

    func close() { window.close() }
}

@MainActor
@Suite struct ClosedWindowTests {
    private let delegate = LibraryAppDelegate()

    @Test func closingTheWindowDoesNotQuit() {
        // As a protocol, because not every delegate has this function. macOS takes a missing
        // one for no, but SwiftUI quits then.
        let answer = (delegate as any NSApplicationDelegate)
            .applicationShouldTerminateAfterLastWindowClosed?(.shared)
        #expect(answer == false)
    }
}

extension WindowTests {
    /// macOS itself brings the window back only if no other one is open.
    @Test func openingChidoriAgainBringsTheWindowBack() async throws {
        let model = PreviewFixtures.makeModel()
        let delegate = LibraryAppDelegate()
        delegate.model = model
        var openedCount = 0
        delegate.showWindow = { openedCount += 1 }
        func clickInTheDock() {
            _ = (delegate as any NSApplicationDelegate)
                .applicationShouldHandleReopen?(.shared, hasVisibleWindows: true)
        }
        let app = await HostedApp(model)
        clickInTheDock()
        #expect(openedCount == 0, "it is there")
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        clickInTheDock()
        #expect(openedCount == 1)
    }

    /// The window has other views once the library is there. That closes nothing.
    @Test func theWindowIsOpenAlsoWhenItsContentChanges() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        try browser.quit()
        let app = await HostedApp(browser.model)
        defer { app.closeForGood() }
        await browser.model.start()
        await app.settle()
        #expect(!browser.model.isWindowClosed)
        await waitUntil { !browser.model.thumbnails.states.isEmpty }
    }

    @Test(arguments: [false, true])
    func thumbnailsWaitForTheWindow(hasSameViews: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let generator = GatedThumbnailGenerator()
        defer { generator.gate.open() }
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": ShuffledBrowser.photos("a", 5)]),
            thumbnailGenerator: generator)
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
        await model.start()
        let app = await HostedApp(model)
        await waitUntil { model.thumbnails.requests.running.count == 5 && generator.callCount > 0 }

        app.closeForGood()
        await app.settle()
        try #require(model.thumbnails.requests.running.isEmpty)
        #expect(model.thumbnails.states.isEmpty)
        await waitUntil { generator.cancelledCount > 0 }
        // A check finds something new, which shows the photos again.
        model.folderSnapshotRevision += 1
        await app.settle()
        #expect(model.thumbnails.requests.running.isEmpty)

        generator.gate.open()
        let next = hasSameViews ? app : await HostedApp(model)
        if hasSameViews { await app.reopen() }
        func loadedCount() -> Int {
            model.thumbnails.states.values.count { if case .loaded = $0 { true } else { false } }
        }
        await waitUntil { loadedCount() == 5 }
        #expect(model.thumbnails.byteCount > 0)

        next.closeForGood()
        await next.settle()
        #expect(loadedCount() == 0)
        #expect(model.thumbnails.byteCount == 0)
    }

    /// SwiftUI keeps the views of a closed window and shows them again. Nothing that the grid and
    /// the filmstrip show has changed then, so they wouldn't ask for their thumbnails. In a whole
    /// window, something else often happens to update them, so this shows only the photos.
    @Test func thumbnailsComeBackAlsoIfNothingElseUpdatesTheViews() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let window = OffscreenWindow(FolderContentsView(model: model, snapshot: try #require(model.currentSnapshot)))
        defer { window.close() }
        func loadedCount() -> Int {
            model.thumbnails.states.values.count { if case .loaded = $0 { true } else { false } }
        }
        await waitUntil { loadedCount() == 12 && model.thumbnails.requests.running.isEmpty }

        model.windowDidClose()
        await waitUntilMainThreadIsIdle()
        await waitUntilMainThreadIsIdle()
        try #require(model.thumbnails.states.isEmpty)
        model.windowDidOpen()
        await waitUntil { loadedCount() == 12 }
    }

    /// macOS can lose track of what a list has in view, and then stays so however far the list is
    /// scrolled (#1096). Here it is no longer told that the list was scrolled.
    @Test(arguments: [ThumbnailGridViewLayout.filmstrip, .grid], [false, true])
    func aListThatMacOSLostTrackOfHasItsPhotosAgain(layout: ThumbnailGridViewLayout, byScrolling: Bool) async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        defer { app.closeForGood() }
        try await app.showNumberedPhotos(200)
        let list = try layout == .grid ? app.grid() : #require(app.filmstrip)
        let scrollView = try #require(list.enclosingScrollView)
        let clip = scrollView.contentView
        func hasPhotos() -> Bool {
            list.visibleItems().contains { !$0.view.isHidden && $0.view.frame.intersects(clip.bounds) }
        }
        func scroll(to place: CGFloat) {
            clip.scroll(to: layout == .grid ? NSPoint(x: 0, y: place) : NSPoint(x: place, y: 0))
            scrollView.reflectScrolledClipView(clip)
        }
        // Nothing that came before may be what brings them back.
        let cells = try #require(list as? ThumbnailCollectionView).cellsInView
        await waitUntil { !cells.isLooking }
        NotificationCenter.default.removeObserver(list, name: NSView.boundsDidChangeNotification, object: clip)
        clip.postsBoundsChangedNotifications = byScrolling
        scroll(to: 2_000)
        await waitUntilMainThreadIsIdle()
        try #require(!hasPhotos())

        if !byScrolling {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: app.window)
        }
        await waitUntil { hasPhotos() }
    }

    /// Another size means work for macOS, which only a list needs that it has lost track of.
    @Test func aListThatFollowsKeepsItsSize() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        defer { app.closeForGood() }
        try await app.showNumberedPhotos(200)
        let clip = try #require(app.grid().enclosingScrollView).contentView
        let cells = try #require(try app.grid() as? ThumbnailCollectionView).cellsInView
        await waitUntil { !cells.isLooking }
        clip.postsFrameChangedNotifications = true
        nonisolated(unsafe) var changes = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: clip, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        try app.scrollGrid(to: 2_000)
        #expect(cells.isLooking)
        await waitUntil { !cells.isLooking }
        #expect(changes == 0)
    }

    @Test(.likeOnTheMaintainersMac, arguments: [false, true])
    func thePhotosAreWhereILeftThem(hasNewMessage: Bool) async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        try await app.showNumberedPhotos(200)
        // Far from what is in view, so that nothing may go there.
        model.selection = MediaSelection([10_190, 10_195], activeID: 10_190)
        await app.settle()
        try app.scrollGrid(to: 2_082)
        let strip = try #require(app.filmstrip?.enclosingScrollView)
        strip.contentView.scroll(to: NSPoint(x: 900, y: 0))
        strip.reflectScrolledClipView(strip.contentView)
        await app.settle()
        if hasNewMessage {
            // It lies over the photos and moves none.
            model.labelError = .failed
            await app.settle()
        }
        let photo = try app.photosInView().range.upperBound
        let before = (try app.cellFrame(ofItem: photo), strip.contentView.bounds.minX)

        app.closeForGood()
        await app.settle()
        let next = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { next.closeForGood() }
        await next.settle()
        #expect(try next.cellFrame(ofItem: photo) == before.0)
        #expect(next.filmstrip?.enclosingScrollView?.contentView.bounds.minX == before.1)
        #expect(model.selection == MediaSelection([10_190, 10_195], activeID: 10_190))
        #expect(model.gridScrollRestore == nil, "it counts only once")
    }

    /// Loupe view and back shows a new grid, which asks macOS again.
    @Test(arguments: PreferredScrollBars.all)
    func aWindowThatOpensAgainHasTheScrollBarsOfTheTest(scrollBars: NSScroller.Style) async throws {
        let before = NSScroller.preferredScrollerStyle
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), scrollBars: scrollBars)
        try await app.showNumberedPhotos(200)
        app.closeForGood()
        #expect(NSScroller.preferredScrollerStyle == before, "for the next test")
        await app.reopen()
        defer { app.closeForGood() }
        app.model.selectItem(10_001)
        app.model.openLoupe()
        await app.settle()
        try #require(app.largePhoto != nil)
        app.model.closeLoupe()
        await waitUntil { app.largePhoto == nil }
        await app.settle()
        #expect(try app.grid().enclosingScrollView?.scrollerStyle == scrollBars)
    }

    /// SwiftUI doesn't say how long a closed window keeps its views.
    @Test func theGridOfTheClosedWindowDoesNotUseUpThePlace() async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let app = await HostedApp(model)
        try await app.showNumberedPhotos(200)
        try app.scrollGrid(to: 2_082)
        await app.settle()
        app.closeForGood()
        await waitUntil { model.gridScrollRestore != nil }
        let place = try #require(model.gridScrollRestore)
        model.consumeScrollRestore(token: place.token, for: .grid)
        #expect(model.gridScrollRestore == place)
    }

    @Test func aLargePhotoIsStillLarge() async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let app = await HostedApp(model)
        try await app.showNumberedPhotos(50)
        // It would ask for the same thumbnail.
        model.showsFilmstrip = false
        model.selectItem(10_007)
        model.openLoupe()
        await waitUntil { app.sharpNumber == 7 }
        app.closeForGood()
        await app.settle()

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await waitUntil { next.sharpNumber == 7 }
        #expect(model.thumbnails[10_007] != nil, "it stands in for the photo")
    }

    @Test func theFilterStaysAndUndoStillWorks() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let model = browser.model
        let photos = Array(browser.shown.prefix(3))
        let app = await HostedApp(model)
        for photo in photos {
            model.selectItem(photo)
            await waitUntil { model.selectedItem != nil }
            await model.setSelectedItemLabel(.red)
        }
        model.toggleFilterLabel(.red)
        await model.waitForFilter()
        await app.settle()
        #expect(browser.shown == photos)
        app.closeForGood()
        await app.settle()

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await next.settle()
        #expect(browser.shown == photos)
        #expect(try next.grid().numberOfItems(inSection: 0) == 3)
        #expect(model.selectedItemID == photos[2])
        let undo = try #require(next.window.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        await model.newestChange?.value
        #expect(try browser.item(photos[2]).colorLabel == nil)
    }

    /// macOS opens it where it was, also partly outside of the screen. Only after an earlier
    /// chidori may it have become wider (`WindowOnScreenTests`).
    @Test func theWindowOpensWhereIClosedIt() async throws {
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        app.closeForGood()
        await app.settle()

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        let screen = try #require(NSScreen.main).visibleFrame
        let place = NSPoint(x: screen.maxX - 500, y: screen.minY)
        next.window.setFrameOrigin(place)
        next.window.isPretendingVisible = true
        defer { next.window.isPretendingVisible = false }
        await next.settle()
        #expect(next.window.frame.width == 960)
        #expect(next.window.frame.origin == place)
    }

    /// What can fail while there is no window, and what VoiceOver says about it.
    fileprivate enum News: CaseIterable {
        case check, label, keyword, indexing, damage

        @MainActor
        func happen(to model: AppModel) {
            switch self {
            case .check: model.rescanError = .failed
            case .label:
                model.labelError = .failed
                model.labelErrorSequence += 1
            case .keyword: model.setKeywordError(.failed)
            case .indexing: model.indexingError = .failed
            case .damage:
                model.catalogBackupStatus = CatalogBackupStatus(
                    folder: PreviewFixtures.backupFolder, isCatalogDamaged: true)
            }
        }

        @MainActor
        func text(_ model: AppModel) -> String? {
            switch self {
            case .check: model.rescanError?.userMessage
            case .label: model.labelError?.userMessage
            case .keyword: model.keywordError?.userMessage
            case .indexing: model.indexingError?.userMessage
            case .damage: model.catalogBackupStatus.map(CatalogBackupText.damaged)
            }
        }
    }

    @Test(arguments: News.allCases)
    fileprivate func whatFailsWithoutTheWindowIsSaidWhenItIsBack(news: News) async throws {
        let model = PreviewFixtures.makeModel()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        model.browserError = .folderNotFound
        model.browserErrorSequence += 1
        let old = try #require(model.browserError).userMessage
        #expect(await announcements.said(in: app).first?.contains(old) == true)

        app.closeForGood()
        await app.settle()
        news.happen(to: model)
        #expect(await announcements.said(in: app) == [], "nobody could read it")

        let next = await HostedApp(model)
        let text = try #require(news.text(model))
        let said = await announcements.said(in: next)
        #expect(said.count == 1)
        #expect(said.first?.contains(text) == true)
        #expect(said.first?.contains(old) == false, "that isn't new")
        #expect(try next.namesInVoiceOverOrder().contains { $0.contains(text) })
        next.closeForGood()
        await next.settle()

        let last = await HostedApp(model)
        defer { last.closeForGood() }
        #expect(await announcements.said(in: last) == [])
    }

    /// The settings say it at once, and the window doesn't repeat it.
    @Test(arguments: [false, true])
    func theSettingsSayWhatHappensThereWithoutTheWindow(isDamage: Bool) async throws {
        let model = PreviewFixtures.makeModel()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        // It is there before the window is closed, so it is no news afterwards.
        model.catalogBackupStatus = CatalogBackupStatus(
            folder: PreviewFixtures.backupFolder, lastBackup: .now, failure: .nasFull)
        let app = await HostedApp(model)
        app.closeForGood()
        await app.settle()
        let settings = await SettingsWindow(model)
        defer { settings.close() }
        _ = announcements.said()
        let text: String
        if isDamage {
            let status = CatalogBackupStatus(folder: PreviewFixtures.backupFolder, isCatalogDamaged: true)
            model.catalogBackupStatus = status
            text = MessageKind.danger.spoken(CatalogBackupText.damaged(status))
        } else {
            model.backupFolderError = .notOnNAS
            text = MessageKind.problem.spoken(BackupFolderActionError.notOnNAS.userMessage)
        }
        await waitUntilMainThreadIsIdle()
        #expect(announcements.said() == [text])

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        #expect(await announcements.said(in: next) == [])
    }

    /// What the settings don't say while they are open.
    enum LeftOut: CaseIterable {
        case failedBackup, damage, refusedFolder
    }

    @Test(arguments: LeftOut.allCases)
    func theWindowSaysWhatTheSettingsLeftOut(news: LeftOut) async throws {
        let model = PreviewFixtures.makeModel()
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        app.closeForGood()
        await app.settle()
        _ = announcements.said()
        let folder = PreviewFixtures.backupFolder
        let failed = CatalogBackupStatus(folder: folder, lastBackup: .now, failure: .nasFull)
        let damaged = CatalogBackupStatus(folder: folder, isCatalogDamaged: true)
        let failure = MessageKind.problem.spoken(CatalogBackupText.failureText(.nasFull, failed))
        let danger = MessageKind.danger.spoken(CatalogBackupText.damaged(damaged))
        let refusal = MessageKind.problem.spoken(BackupFolderActionError.notOnNAS.userMessage)
        switch news {
        case .failedBackup: model.catalogBackupStatus = failed
        case .damage: model.catalogBackupStatus = damaged
        case .refusedFolder: model.backupFolderError = .notOnNAS
        }
        let settings = await SettingsWindow(model)
        defer { settings.close() }
        #expect(announcements.said() == [], "it is only news for whoever was there before")
        if news == .refusedFolder {
            model.catalogBackupStatus = damaged
        } else {
            model.backupFolderError = .notOnNAS
        }
        await waitUntilMainThreadIsIdle()
        #expect(announcements.said() == [news == .refusedFolder ? danger : refusal])

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        let expected = switch news {
        case .failedBackup: failure
        case .damage: danger
        case .refusedFolder: refusal
        }
        #expect(await announcements.said(in: next) == [expected])
    }

    @Test func menusAreGrayWithoutTheWindow() async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        try await app.showNumberedPhotos(200)
        model.selection = MediaSelection([10_002, 10_003], activeID: 10_002)
        await app.settle()
        let before = usableItems(model)
        try #require(before.isSuperset(of: [
            "Select None", "Grid", "Hide Sidebar", "Reveal in Finder", "Check for Changes", "Add Keywords…",
        ]), "\(before.sorted())")
        app.closeForGood()
        await app.settle()
        #expect(usableItems(model) == ["Check for Changes", "Index Details", "Event Log", "Statistics"])

        let next = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { next.closeForGood() }
        await next.settle()
        #expect(usableItems(model) == before)
    }

    /// The other actions that need no window depend on what goes on.
    @Test func indexingCanBeStoppedWithoutTheWindow() {
        let withoutWindow: [LibraryStatusControl] = [
            .pause, .resume, .stopRescan, .stopFolderCheck, .checkVolume, .retryFailed, .start(.checkForChanges),
        ]
        #expect(withoutWindow.allSatisfy { !$0.needsWindow })
        // These ask in the window, or are about the folders selected there.
        let withWindow: [LibraryStatusControl] = [
            .abandon, .start(.chooseFolders), .start(.indexRemaining), .start(.indexEverything),
            .start(.reindexEverything), .start(.indexFolders(FoldersToIndex(ids: [1], hasUnfinished: true))),
            .start(.checkFolders([1])),
        ]
        #expect(withWindow.allSatisfy { $0.needsWindow })
    }

    /// SwiftUI looks at an item again only when macOS asks, such as when its menu opens. Until
    /// then, a key would do what it did the last time: nothing, or something without a window.
    /// A menu made for a test is asked each time a key is pressed, unlike the app's own.
    @Test func theMenuBarIsUpdatedWithTheWindow() async throws {
        @MainActor
        final class Asked: NSObject, NSMenuDelegate {
            let model: AppModel
            var withClosedWindow: [Bool] = []
            init(_ model: AppModel) { self.model = model }
            func menuNeedsUpdate(_ menu: NSMenu) { withClosedWindow.append(model.isWindowClosed) }
        }
        let model = PreviewFixtures.makeModel()
        let app = await HostedApp(model)
        let asked = Asked(model)
        let submenu = NSMenu()
        submenu.delegate = asked
        let bar = NSMenu()
        bar.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = submenu
        let usual = NSApplication.shared.mainMenu
        NSApplication.shared.mainMenu = bar
        defer { NSApplication.shared.mainMenu = usual }
        asked.withClosedWindow = []
        app.closeForGood()
        await waitUntilMainThreadIsIdle()
        #expect(asked.withClosedWindow == [true])
        let next = await HostedApp(model)
        defer { next.closeForGood() }
        #expect(asked.withClosedWindow == [true, false])
    }

    @Test func keysInTheMenuBarFollowTheWindow() async throws {
        let model = try makeLoupeModel(NumberedPhotoLoader())
        let app = await HostedApp(model)
        try await app.showNumberedPhotos(20)
        model.selectItem(10_002)
        await app.settle()

        let bar = NSMenu()
        let submenu = NSHostingMenu(rootView: GridMenuItems(model: model))
        bar.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = submenu
        let usual = NSApplication.shared.mainMenu
        NSApplication.shared.mainMenu = bar
        defer { NSApplication.shared.mainMenu = usual }
        func press(_ key: String) throws -> Bool {
            bar.performKeyEquivalent(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)))
        }
        app.closeForGood()
        await app.settle()
        #expect(try !press("e"), "it belongs to whatever has the keyboard")
        #expect(model.loupe == nil)

        let next = await HostedApp(model)
        defer { next.closeForGood() }
        await next.settle()
        #expect(try press("e"))
        #expect(model.loupe != nil)
    }
}
#endif
