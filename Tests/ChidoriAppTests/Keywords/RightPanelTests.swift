// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let f8 = "\u{F70B}"
private let oneFolder = Set(["Family", "Italy > Rome"])

/// The keywords of the made-up library. Reads can fail, or wait for a gate.
private final class KeywordCatalogProbe: KeywordCatalog, @unchecked Sendable {
    private let base: PhotoKeywords
    private let lock = NSLock()
    private var fails = false
    private var gate: AppTestGate?
    private var reads = 0

    init(_ base: PhotoKeywords) { self.base = base }

    var readCount: Int { lock.withLock { reads } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }
    func blockNextRead(with gate: AppTestGate) { lock.withLock { self.gate = gate } }

    func keywordTree() throws -> KeywordTree { try base.all() }

    func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> [Int64: Int] {
        let (fails, gate) = lock.withLock {
            defer { self.gate = nil }
            return (self.fails, self.gate)
        }
        if fails {
            lock.withLock { reads += 1 }
            gate?.blockUntilOpen()
            throw CatalogError.storageFailure
        }
        // A slow read has what was in the catalog when it started.
        let counts = try base.counts(ofSelection: itemIDs)
        // Not before, so that a test can change the catalog once this read is over.
        lock.withLock { reads += 1 }
        gate?.blockUntilOpen()
        return counts
    }

    func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        try base.deletionSize(of: keywordID)
    }
}

@MainActor
private func makeModel() throws -> (AppModel, KeywordCatalogProbe) {
    let model = PreviewFixtures.makeModel()
    var environment = try #require(model.environment)
    let probe = KeywordCatalogProbe(environment.photoKeywords)
    let database = try #require(environment.catalogStore as? any CatalogWriter)
    environment.photoKeywords = PhotoKeywords(catalog: probe, writer: database)
    model.environment = environment
    return (model, probe)
}

@MainActor
private func select(_ names: [String], in model: AppModel) throws {
    model.selectItem(nil)
    for name in names {
        model.toggleItem(try #require(model.folderContents?.items.first { $0.displayName == name }).id)
    }
}

@MainActor
private func paths(_ model: AppModel) -> [String]? { model.shownKeywords?.entries?.map(\.path) }

@MainActor
@Test func thePanelShowsTheKeywordsOfOnePhotoWithTheirParents() async throws {
    let (model, _) = try makeModel()
    try select(["beach.jpg"], in: model)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == ["Family", "Italy > Rome"])
    try select(["harbor.jpg"], in: model)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == [])
}

/// Swift doesn't promise that whoever waits for the first read goes on before whoever waits
/// for the second. Both are about the same photo.
@MainActor
@Test func anOlderReadThatEndsLastChangesNothing() async throws {
    let (model, _) = try makeModel()
    try select(["beach.jpg"], in: model)
    await model.readKeywords(of: model.itemsForKeywords)
    let before = SelectionKeywords(itemIDs: model.itemsForKeywords, counts: [:], tree: try KeywordTree([]))
    model.showKeywords(before, from: Task { before })
    #expect(paths(model) == ["Family", "Italy > Rome"])
    // The newest one counts.
    let read = try #require(model.keywordRead)
    model.showKeywords(before, from: read)
    #expect(paths(model) == [])
}

@MainActor
@Test func thePanelSaysHowManyOfThePhotosHaveAKeyword() async throws {
    let (model, _) = try makeModel()
    try select(["beach.jpg", "sunset.jpg", "forest.jpg"], in: model)
    await model.readKeywords(of: model.itemsForKeywords)
    let entries = try #require(model.shownKeywords?.entries)
    #expect(entries.map(\.count) == [3, 1])
    #expect(entries.map { KeywordText.share($0.count, of: 3) } == ["All 3", "1 of 3"])
    #expect(entries.map { KeywordText.spoken($0, of: 3) }
        == ["Family, on all 3 photos and videos", "Italy > Rome, on 1 of 3 photos and videos"])
    // One photo needs no number.
    #expect(KeywordText.share(1, of: 1) == nil)
    #expect(KeywordText.spoken(entries[0], of: 1) == "Family")
}

@MainActor
@Test func inLoupeViewThePanelIsAboutThePhotoShown() async throws {
    let (model, _) = try makeModel()
    try select(["beach.jpg", "sunset.jpg"], in: model)
    model.chooseItem(try #require(model.folderContents?.items.first { $0.displayName == "sunset.jpg" }).id)
    model.openLoupe()
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.itemsForKeywords.count == 1)
    #expect(paths(model) == ["Family"])
    model.stepToPhoto(forward: false)
    // Not for a moment those of the photo before.
    #expect(model.shownKeywords == nil)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(paths(model) == ["Family", "Italy > Rome"])
}

/// The photos can change before the panel's task is canceled.
@MainActor
@Test func aRequestForPhotosThatAreNoLongerSelectedReadsNothing() async throws {
    let (model, probe) = try makeModel()
    try select(["beach.jpg"], in: model)
    let earlier = model.itemsForKeywords
    try select(["sunset.jpg"], in: model)
    await model.readKeywords(of: earlier)
    #expect(probe.readCount == 0)
}

@MainActor
@Test func keywordsAreSortedAsInFinder() async throws {
    let (model, _) = try makeModel()
    let harbor = try #require(model.folderContents?.items.first { $0.displayName == "harbor.jpg" })
    let choices = try KeywordPath.list(in: "10, 2, b, A").map { KeywordChoice.new($0, inside: nil) }
    _ = try #require(model.environment).photoKeywords.add(choices, to: [harbor])
    try select(["harbor.jpg"], in: model)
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
            with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0,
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

    private func all(_ view: NSView?) -> [NSView] {
        view.map { [$0] + $0.subviews.flatMap(all) } ?? []
    }

    private func panelList(_ app: HostedApp) throws -> NSOutlineView {
        try #require(all(app.window.contentView).compactMap { $0 as? NSOutlineView }
            .first { $0.accessibilityLabel() != "Folders" })
    }

    /// What VoiceOver finds in the panel. Its rows are views of SwiftUI inside of AppKit's list.
    private func panelElements(_ app: HostedApp) throws -> [NSObject] {
        func collect(_ element: NSObject) -> [NSObject] {
            guard element.responds(to: Selector(("accessibilityRole"))) else { return [] }
            return [element]
                + (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap(collect)
        }
        return try all(panelList(app)).dropFirst().flatMap(collect)
    }

    private func panelTexts(_ app: HostedApp) throws -> Set<String> {
        Set(try panelElements(app).flatMap { element in
            ["accessibilityLabel", "accessibilityValue"].compactMap { element.value(forKey: $0) as? String }
        })
    }

    @Test func aKeyShowsThePanelAndHidesItAgain() async throws {
        let (model, _) = try makeModel()
        let app = await openApp(model)
        defer { app.close() }
        try await app.showPhotos(200)
        try await app.scrollGrid(to: 1_330)
        await app.settle()
        let before = try app.photosInView().range.lowerBound
        try await pressF8(app)
        try await photosEnd(app, at: 959)
        #expect(try app.photosInView().range.contains(before))
        try await pressF8(app)
        try await photosEnd(app, at: 1_200)
        #expect(try app.photosInView().range.lowerBound == before)
    }

    /// Pressed again before SwiftUI has shown the first change. On the screen, because
    /// macOS sizes a window there that it leaves alone while it is hidden.
    @Test(arguments: [720.0, 960, 1_100, 1_400, 9_000])
    func pressingTheKeyOftenKeepsTheWindowAndThePanelRight(openedAt: CGFloat) async throws {
        let (model, _) = try makeModel()
        let app = await openApp(model, size: NSSize(width: openedAt, height: 600))
        defer { app.close() }
        app.window.orderFrontRegardless()
        await app.settle()
        // macOS makes a window that is wider than the screen fit. GitHub's Mac has a small one.
        let width = app.window.frame.width
        try #require(width <= openedAt)
        for presses in [1, 2, 3] {
            for _ in 1...presses { model.toggleRightPanel() }
            let expected = model.showsRightPanel ? max(width, 960) : width
            try await photosEnd(app, at: model.showsRightPanel ? expected - 241 : expected)
            #expect(app.window.frame.width == expected)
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

    @Test func thePanelMakesTheSmallestWindowWider() async throws {
        let (model, _) = try makeModel()
        let app = await openApp(model, size: HostedApp.smallest)
        defer { app.close() }
        #expect(try #require(app.window.contentView).frame.width == HostedApp.smallest.width)
        try await pressF8(app)
        #expect(app.window.contentView?.frame.width == 960)
        // The user can't make it narrower either.
        #expect(app.window.contentMinSize.width == 960)
        let smallest = NSSize(width: 960, height: HostedApp.smallest.height)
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

    @Test func theWindowAtTheEdgeOfTheScreenStaysOnIt() async throws {
        let (model, _) = try makeModel()
        let app = await openApp(model, size: HostedApp.smallest)
        defer { app.close() }
        app.window.orderFrontRegardless()
        let screen = try #require(app.window.screen).visibleFrame
        app.window.setFrameOrigin(NSPoint(x: screen.maxX - 720, y: screen.minY))
        await app.settle()
        let before = app.window.frame
        try await pressF8(app)
        await waitUntil { app.window.contentMinSize.width == 960 }
        #expect(app.window.frame.maxX == screen.maxX)
        #expect(app.window.frame.width == 960)
        try await pressF8(app)
        await waitUntil { app.window.contentMinSize.width == 720 }
        #expect(app.window.frame == before)

        // What the user did to the window meanwhile stays.
        try await pressF8(app)
        await waitUntil { app.window.contentMinSize.width == 960 }
        app.window.setFrameOrigin(NSPoint(x: screen.minX, y: screen.minY))
        let moved = app.window.frame
        try await pressF8(app)
        await waitUntil { app.window.contentMinSize.width == 720 }
        #expect(app.window.frame == moved)
    }

    @Test func theKeyDoesNothingWhileITypeAText() async throws {
        let (model, _) = try makeModel()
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
        #expect(try menuItem(makeModel().0).item.isEnabled)
        model.showsRightPanel = true
        let app = await openApp(model, size: HostedApp.smallest)
        defer { app.close() }
        #expect(app.window.contentMinSize.width == 720)
    }

    @Test func theWiderWindowStaysOnTheScreen() {
        let screen = NSRect(x: 100, y: 0, width: 1_400, height: 900)
        func start(from x: CGFloat) -> CGFloat {
            let frame = LibraryPanelsView.frame(
                NSRect(x: x, y: 50, width: 720, height: 552), widenedTo: 960, on: screen)
            #expect(frame.size == NSSize(width: 960, height: 552))
            return frame.minX
        }
        #expect(start(from: 200) == 200)
        #expect(start(from: 780) == 540)
        let narrow = NSRect(x: 100, y: 0, width: 900, height: 900)
        #expect(LibraryPanelsView.frame(screen, widenedTo: 960, on: narrow).minX == 100)
    }

    @Test func thePanelFollowsTheSelection() async throws {
        let (model, probe) = try makeModel()
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        _ = try panelList(app)
        func shows(_ texts: Set<String>) async throws {
            await waitUntil { (try? self.panelTexts(app).isSuperset(of: texts)) == true }
            #expect(try panelTexts(app).isSuperset(of: texts))
        }
        try await app.select("beach.jpg")
        try await shows(oneFolder)
        #expect(try !panelTexts(app).contains("Italy"))
        try select(["beach.jpg", "sunset.jpg"], in: model)
        try await shows(["Family, on all 2 photos and videos", "Italy > Rome, on 1 of 2 photos and videos"])
        try await app.select("harbor.jpg")
        try await shows([KeywordText.noKeywords])
        try await app.select(nil)
        try await shows([KeywordText.nothingSelected])

        probe.setFails(true)
        try await app.select("beach.jpg")
        try await shows([KeywordText.notRead])
        #expect(try !panelTexts(app).contains(KeywordText.noKeywords))
        // The error isn't about another photo.
        let gate = AppTestGate()
        probe.blockNextRead(with: gate)
        try await app.select("sunset.jpg")
        #expect(try !panelTexts(app).contains(KeywordText.notRead))
        gate.open()
        try await shows([KeywordText.notRead])
        try await app.select("beach.jpg")
        try await shows([KeywordText.notRead])
        probe.setFails(false)
        let button = try #require(panelElements(app).first {
            $0.value(forKey: "accessibilityRole") as? String == "AXButton"
                && $0.value(forKey: "accessibilityLabel") as? String == "Try Again to Read the Keywords"
        })
        _ = button.perform(Selector(("accessibilityPerformPress")))
        try await shows(oneFolder)
    }

    @Test func goingThroughPhotosQuicklyReadsOnlyTheLastOne() async throws {
        let (model, probe) = try makeModel()
        model.selectItem(nil)
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        let gate = AppTestGate()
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
        let (model, probe) = try makeModel()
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
        let (model, probe) = try makeModel()
        model.selectItem(nil)
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        // The first read is still running, with what the catalog had before.
        let gate = AppTestGate()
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
        let (model, _) = try makeModel()
        model.showsRightPanel = true
        let app = await openApp(model)
        defer { app.close() }
        try await app.select("beach.jpg")
        try #require(app.window.makeFirstResponder(panelList(app)))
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
