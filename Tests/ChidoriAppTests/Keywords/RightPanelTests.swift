// Scenarios: features/labeling/keywording-panel.feature, features/browsing/smallest-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let f8 = "\u{F70B}"
private let oneFolder = Set(["Family", "Italy > Rome"])

@MainActor
private func paths(_ model: AppModel) -> [String]? { model.shownKeywords?.entries?.map(\.path) }

@MainActor
@Test func thePanelShowsTheKeywordsOfOnePhotoWithTheirParents() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == ["Family", "Italy > Rome"])
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == [])
}

/// Swift doesn't promise that whoever waits for the first read goes on before whoever waits
/// for the second. Both are about the same photo.
@MainActor
@Test func anOlderReadThatEndsLastChangesNothing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    let before = KeywordRead(
        shown: SelectionKeywords(itemIDs: model.itemsForKeywords, counts: KeywordCounts(), tree: try KeywordTree([])), tree: nil
    )
    model.showKeywords(before, from: Task { before })
    #expect(paths(model) == ["Family", "Italy > Rome"])
    // The newest one counts.
    let read = try #require(model.keywordRead)
    model.showKeywords(before, from: read)
    #expect(paths(model) == [])
}

@MainActor
@Test func thePanelSaysHowManyOfThePhotosHaveAKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg", "sunset.jpg", "forest.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    let shown = try #require(model.shownKeywords)
    let entries = try #require(shown.entries)
    #expect(entries.map(\.count) == [3, 1])
    #expect(entries.map { KeywordText.share($0.count, of: 3) } == [nil, "1 of 3"], "one line is about all of them")
    #expect(entries.map { KeywordText.spoken($0, in: shown) }
        == ["Family, on all 3 photos and videos", "Italy > Rome, on 1 of 3 photos and videos"])
    // One photo needs no number.
    #expect(KeywordText.share(1, of: 1) == nil)
    try model.select(["sunset.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    let one = try #require(model.shownKeywords)
    #expect(one.entries?.map { KeywordText.spoken($0, in: one) } == ["Family"])
}

@MainActor
@Test func inLoupeViewThePanelIsAboutAllSelectedPhotos() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["beach.jpg", "sunset.jpg"])
    let sunset = try #require(model.folderContents?.items.first { $0.displayName == "sunset.jpg" }).id
    model.chooseItem(sunset)
    model.openLoupe()
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.itemsForKeywords.count == 2)
    #expect(paths(model) == ["Family", "Italy > Rome"])
    model.stepToPhoto(forward: false)
    #expect(model.selectedItemID != sunset && paths(model) == ["Family", "Italy > Rome"])
    model.selectItem(sunset)
    // Not for a moment those of the photos before.
    #expect(model.shownKeywords == nil)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == ["Family"])
}

/// The photos can change before the panel's task is canceled.
@MainActor
@Test func aRequestForPhotosThatAreNoLongerSelectedReadsNothing() async throws {
    let (model, probe) = try makeKeywordModel()
    try model.select(["beach.jpg"])
    let earlier = model.itemsForKeywords
    try model.select(["sunset.jpg"])
    await model.readKeywords(of: earlier)
    #expect(probe.readCount == 0)
}

@MainActor
@Test func keywordsAreSortedAsInFinder() async throws {
    let (model, _) = try makeKeywordModel()
    let harbor = try #require(model.folderContents?.items.first { $0.displayName == "harbor.jpg" })
    let choices = try KeywordPath.list(in: "10, 2, b, A").map { KeywordChoice.new($0, inside: nil) }
    _ = try #require(model.environment).photoKeywords.add(choices, to: [harbor])
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == ["2", "10", "A", "b"])
}

extension WindowTests {
    private func openApp(
        _ model: AppModel, size: NSSize = NSSize(width: 1_200, height: 800)
    ) async -> HostedApp {
        await HostedApp(model, size: size)
    }

    private func menuItem(_ model: AppModel) throws -> (menu: NSMenu, item: NSMenuItem) {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return (menu, try #require(menu.items.first { $0.keyEquivalent == f8 }))
    }

    private func pressF8(_ app: HostedApp) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: app.window.windowNumber, context: nil, characters: f8,
            charactersIgnoringModifiers: f8, isARepeat: false, keyCode: 0))
        // The menu item looks at the app's current event. Taking one from the queue would
        // start the app, which ends the test process.
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        try #require(NSApplication.shared.currentEvent === event)
        try #require(menuItem(app.model).menu.performKeyEquivalent(with: event), "a menu item takes the key")
        await app.settle()
    }

    private func photosEnd(_ app: HostedApp, at end: CGFloat) async throws {
        await waitUntil { (try? app.gridFrame().maxX) == end }
        #expect(try app.gridFrame().maxX == end)
    }

    @Test func aKeyShowsThePanelAndHidesItAgain() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await openApp(model)
        defer { app.close() }
        try await app.showPhotos(200)
        try app.scrollGrid(to: 1_330)
        await app.settle()
        let before = try app.photosInView().range.lowerBound
        try await pressF8(app)
        try await photosEnd(app, at: 959)
        #expect(try app.photosInView().range.contains(before))
        try await pressF8(app)
        try await photosEnd(app, at: 1_200)
        #expect(try app.photosInView().range.lowerBound == before)
    }

    /// macOS closes it once the user has dragged its edge far enough to the window's.
    @Test func thePanelClosedByItsEdgeIsHiddenAndComesBackAsItWas() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        try await photosEnd(app, at: 959)
        try #require(app.window.makeFirstResponder(try app.panelLists()[0]))
        // What dragging the edge does.
        try #require(app.views(NSSplitView.self).first).setPosition(1_150, ofDividerAt: 0)
        try await photosEnd(app, at: 1_200)
        await app.settle()
        #expect(!model.showsRightPanel)
        app.expectKeyboard(in: try app.grid())
        try await pressF8(app)
        try await photosEnd(app, at: 959)
        #expect(model.showsRightPanel)
    }

    /// Pressed again before SwiftUI has shown the first change. On the screen, because
    /// macOS sizes a window there that it leaves alone while it is hidden.
    @Test(arguments: [960.0, 1_100, 1_400, 9_000])
    func pressingTheKeyOftenKeepsTheWindowAndThePanelRight(openedAt: CGFloat) async throws {
        let (model, _) = try makeKeywordModel()
        let app = await openApp(model, size: NSSize(width: openedAt, height: 600))
        defer { app.close() }
        app.window.openUnseen()
        await app.settle()
        // macOS makes a window that is wider than the screen fit. GitHub's Mac has a small one.
        let frame = app.window.frame
        try #require(frame.width <= openedAt)
        for presses in [1, 2, 3] {
            for _ in 1...presses { model.toggleRightPanel() }
            try await photosEnd(app, at: model.showsRightPanel ? frame.width - 241 : frame.width)
            #expect(app.window.frame == frame)
        }
        #expect(!model.showsRightPanel)
    }

    @Test func thePanelIsAsILeftIt() throws {
        let name = "RightPanelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = AppModel(loupeDefaults: defaults)
        #expect(!first.showsRightPanel)
        #expect(first.expandsKeywording)
        first.toggleRightPanel()
        first.expandsKeywording = false
        let second = AppModel(loupeDefaults: defaults)
        #expect(second.showsRightPanel)
        #expect(!second.expandsKeywording)
    }

    @Test func openingAndClosingASectionLeavesThePhotosWhereTheyAre() async throws {
        let (model, _) = try makeKeywordModel()
        await model.readKeywordTree()
        try model.select(["harbor.jpg"])
        await model.addKeywords("Boats")
        try model.select(["sunset.jpg"])
        model.showsRightPanel = true
        model.expandsKeywording = false
        let app = await openApp(model)
        defer { app.close() }
        // Its message is above the photos.
        model.addRecentKeyword(try #require(model.recentKeywords.first))
        await model.newestChange?.value
        try #require(model.keywordNotice != nil)
        await app.settle()
        let photos = try app.gridFrame()
        let photo = try app.cellFrame(ofItem: 0)
        func rowCount() throws -> Int { try app.panelLists().map(\.numberOfRows).reduce(0, +) }
        for number in 0..<3 {
            for time in 1...2 {
                let count = try rowCount()
                try app.pressPanelTriangle(number)
                await app.settle()
                #expect(try rowCount() != count, "section \(number), \(time)")
                #expect(try app.gridFrame() == photos, "section \(number), \(time)")
                #expect(try app.cellFrame(ofItem: 0) == photo, "section \(number), \(time)")
            }
        }
    }

    @Test(.likeOnTheMaintainersMac) func theSmallestWindowHasRoomForThePanel() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await openApp(model, size: HostedApp.smallest)
        defer { app.close() }
        try await pressF8(app)
        let smallest = HostedApp.smallest
        #expect(app.window.contentView?.frame.width == smallest.width)
        // As wide as the sidebar gets.
        try app.splitView().setPosition(1_000, ofDividerAt: 0)
        await app.settle()
        #expect(try app.folderPaneWidth() == 300)
        #expect(try app.gridFrame().width >= 410)
        #expect(app.model.gridRow.columns >= 2)
        #expect(try app.gridFrame().maxX <= smallest.width - 241)
        #expect(try app.showsFullRow())
        for (name, frame) in try app.buttons() {
            #expect(app.window.convertFromScreen(frame).maxX <= smallest.width, "\(name)")
        }
        // Separators of the split views are never visible.
        let hidden = try #require(app.window.toolbar).items
            .filter { !$0.isVisible && !$0.itemIdentifier.rawValue.contains("splitViewSeparator") }
        #expect(hidden.map(\.itemIdentifier.rawValue) == [])
    }

    /// On the screen, as above, as small as the user can make it and at the edge.
    private func openAtTheEdge(_ model: AppModel) async throws -> HostedApp {
        let app = await openApp(model)
        app.window.openUnseen()
        app.window.setContentSize(app.window.contentMinSize)
        let screen = try #require(app.window.screen).visibleFrame
        app.window.setFrameOrigin(NSPoint(x: screen.maxX - app.window.frame.width, y: screen.minY))
        await app.settle()
        return app
    }

    @Test func noPanelChangesTheSizeOrThePlaceOfTheWindow() async throws {
        let (model, _) = try makeKeywordModel()
        let app = try await openAtTheEdge(model)
        defer { app.close() }
        let frame = app.window.frame
        for time in 1...2 {
            try await pressF8(app)
            #expect(app.window.frame == frame, "the right panel, \(time)")
            model.toggleFilmstrip()
            await app.settle()
            #expect(app.window.frame == frame, "the filmstrip, \(time)")
        }
    }

    /// The sidebar has to slide by itself here: ending its slide early, as `toggleSidebar`
    /// of the hosted app does, makes a window on the screen wider.
    @Test(
        .enabled("macOS slides nothing while the display sleeps") { PretendWindow.canBePictured },
        arguments: [false, true]
    )
    func theSidebarChangesNeitherTheSizeNorThePlaceOfTheWindow(showsPanel: Bool) async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = showsPanel
        let app = try await openAtTheEdge(model)
        defer { app.close() }
        let frame = app.window.frame
        for start in [0.0, 260, 0, 260] {
            model.toggleSidebar()
            await waitUntil { (try? app.gridFrame().minX) == start && (try? app.splitView().inLiveResize) == false }
            await app.settle()
            #expect(app.window.frame == frame, "the photos start at \(start)")
        }
    }

    @Test func theKeyDoesNothingWhileITypeAText() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await openApp(model)
        defer { app.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        try #require(app.window.makeFirstResponder(field))
        try await pressF8(app)
        #expect(!model.showsRightPanel)
        app.window.makeFirstResponder(try app.grid())
        try await pressF8(app)
        #expect(model.showsRightPanel)
    }

    @Test func withoutALibraryThereIsNoPanel() async throws {
        let model = PreviewFixtures.makeNoRootModel()
        #expect(try !menuItem(model).item.isEnabled)
        #expect(try menuItem(makeKeywordModel().0).item.isEnabled)
        model.showsRightPanel = true
        let app = await openApp(model, size: HostedApp.smallest)
        defer { app.close() }
        #expect(app.views(NSOutlineView.self).isEmpty)
    }

    @Test func thePanelFollowsTheSelection() async throws {
        let (model, probe) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        _ = try app.panelList()
        func shows(_ texts: Set<String>) async throws {
            await waitUntil { (try? app.panelTexts().isSuperset(of: texts)) == true }
            #expect(try app.panelTexts().isSuperset(of: texts))
        }
        try await app.select("beach.jpg")
        try await shows(oneFolder)
        #expect(try !app.panelTexts().contains("Italy"))
        try model.select(["beach.jpg", "sunset.jpg"])
        try await shows(["Family, on all 2 photos and videos", "Italy > Rome, on 1 of 2 photos and videos"])
        try await shows(["Keywords of 2 photos and videos"])
        #expect(try !app.panelTexts().contains("All 2"))
        try await app.select("harbor.jpg")
        try await shows([KeywordText.noKeywords])
        #expect(try !app.panelTexts().contains { $0.hasPrefix("Keywords of") })
        try await app.select(nil)
        try await shows([KeywordText.nothingSelected])

        probe.setFails(true)
        try await app.select("beach.jpg")
        try await shows([KeywordText.notRead])
        #expect(try !app.panelTexts().contains(KeywordText.noKeywords))
        // The error isn't about another photo.
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        try await app.select("sunset.jpg")
        #expect(try !app.panelTexts().contains(KeywordText.notRead))
        gate.open()
        try await shows([KeywordText.notRead])
        try await app.select("beach.jpg")
        try await shows([KeywordText.notRead])
        probe.setFails(false)
        let button = try #require(app.panelElements().first {
            $0.value(forKey: "accessibilityRole") as? String == "AXButton"
                && $0.value(forKey: "accessibilityLabel") as? String == "Try Again to Read the Keywords"
        })
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        try await shows(oneFolder)
    }

    @Test func goingThroughPhotosQuicklyReadsOnlyTheLastOne() async throws {
        let (model, probe) = try makeKeywordModel()
        model.selectItem(nil)
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        try await app.select("beach.jpg")
        await waitUntil { probe.readCount == 1 }
        for name in ["harbor.jpg", "forest.jpg", "sunset.jpg"] {
            try await app.select(name)
            #expect(model.shownKeywords == nil, "\(name)")
        }
        gate.open()
        await waitUntil { model.shownKeywords != nil }
        #expect(paths(model) == ["Family"])
        #expect(probe.readCount == 2)
    }

    @Test func theHiddenPanelReadsNothing() async throws {
        let (model, probe) = try makeKeywordModel()
        let app = await openApp(model)
        defer { app.close() }
        try await app.select("beach.jpg")
        // Hidden from the start, and after it was shown.
        #expect(probe.readCount == 0)
        try await pressF8(app)
        await waitUntil { paths(model) == ["Family", "Italy > Rome"] }
        #expect(probe.readCount == 1)
        try await pressF8(app)
        try await photosEnd(app, at: 1_200)
        for name in ["harbor.jpg", "forest.jpg", "sunset.jpg"] {
            try await app.select(name)
        }
        #expect(probe.readCount == 1)
        try await pressF8(app)
        await waitUntil { paths(model) == ["Family"] }
        #expect(paths(model) == ["Family"])
        #expect(probe.readCount == 2)
    }

    /// A check of the folder can move keywords between photos.
    @Test func thePanelReadsAgainWhenTheFolderWasReadAgain() async throws {
        let (model, probe) = try makeKeywordModel()
        model.selectItem(nil)
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        // The first read is still running, with what the catalog had before.
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        try await app.select("harbor.jpg")
        await waitUntil { probe.readCount == 1 }
        let harbor = try #require(model.folderContents?.items.first { $0.displayName == "harbor.jpg" })
        let environment = try #require(model.environment)
        let choices = try KeywordPath.list(in: "Boats").map { KeywordChoice.new($0, inside: nil) }
        _ = try environment.photoKeywords.add(choices, to: [harbor])
        let folder = try #require(model.folderContents?.folder)
        model.showFolderContents(try environment.getFolderContentsPage.execute(folderID: folder.id))
        await app.settle()
        gate.open()
        await waitUntil { probe.readCount == 2 }
        await waitUntil { paths(model) == ["Boats"] }
    }

    @Test func hidingThePanelGivesTheKeyboardToThePhotos() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        try await app.select("beach.jpg")
        // The Keyword List leaves it to the field above it.
        try #require(app.window.makeFirstResponder(app.panelLists()[0]))
        try await pressF8(app)
        #expect(app.window.firstResponder === (try app.grid()))

        // Another view that has the keyboard keeps it.
        try await pressF8(app)
        try #require(app.window.makeFirstResponder(app.folderTree()))
        try await pressF8(app)
        #expect(app.window.firstResponder === (try app.folderTree()))

        // So does one in the toolbar above the panel.
        final class Control: NSView { override var acceptsFirstResponder: Bool { true } }
        try await pressF8(app)
        let control = Control(frame: NSRect(x: 1_150, y: 760, width: 20, height: 20))
        try #require(app.window.contentView?.superview).addSubview(control)
        try #require(app.window.makeFirstResponder(control))
        try await pressF8(app)
        #expect(app.window.firstResponder === control)
    }
}
#endif
