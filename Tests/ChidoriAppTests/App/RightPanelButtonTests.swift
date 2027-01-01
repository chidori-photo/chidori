// Scenarios: features/browsing/library-window.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let show = "Show Right Panel"
private let hide = "Hide Right Panel"

@MainActor
private extension HostedApp {
    /// The button for the right panel in the window's toolbar, by what it is called now.
    func panelButton(sourceLocation: SourceLocation = #_sourceLocation) throws -> (element: NSObject, frame: NSRect) {
        var found: [NSObject] = []
        for item in try #require(window.toolbar).items where item.isVisible {
            func search(_ element: NSObject) {
                guard element.responds(to: NSSelectorFromString("accessibilityRole")) else { return }
                if element.value(forKey: "accessibilityRole") as? String == "AXButton",
                   [show, hide].contains(element.value(forKey: "accessibilityLabel") as? String) {
                    found.append(element)
                }
                (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(search)
            }
            item.view.map(search)
        }
        try #require(found.count == 1, "the toolbar has one button for the right panel", sourceLocation: sourceLocation)
        let frame = try #require(found[0].value(forKey: "accessibilityFrame") as? NSRect)
        return (found[0], window.convertFromScreen(frame))
    }

    func text(_ property: String) throws -> String? {
        try panelButton().element.value(forKey: property) as? String
    }

    /// Clicks on it with the mouse.
    func clickPanelButton() async throws {
        let middle = NSPoint(x: try panelButton().frame.midX, y: try panelButton().frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1)))
        }
        await settle()
    }

    /// The item in the View menu, which has F8.
    func panelMenu() throws -> (menu: NSMenu, item: Int) {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return (menu, try #require(menu.items.firstIndex { [show, hide].contains($0.title) }))
    }

    /// Where the photos in view are, by their positions.
    func photoFrames() throws -> [Int: NSRect] {
        let photos = try grid().indexPathsForVisibleItems().map(\.item)
        return Dictionary(uniqueKeysWithValues: try photos.map { ($0, try cellFrame(ofItem: $0)) })
    }

    /// All that the toolbar has at the right, in the window, without what the button for the
    /// panel is called.
    func framesInToolbar() throws -> [String: NSRect] {
        let views = try #require(window.toolbar).items.filter(\.isVisible).compactMap(\.view)
        let frames = try controls(Self.buttonRoles.union(["AXRadioButton"]), in: views).map { name, frame in
            ([show, hide].contains(name) ? "Right Panel" : name, window.convertFromScreen(frame))
        }
        return Dictionary(uniqueKeysWithValues: frames).filter { !$0.key.hasSuffix("Sidebar") }
    }
}

extension WindowTests {
    @Test(.likeOnTheMaintainersMac) func theButtonDoesWhatTheMenuItemDoes() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.openForSheets()
        app.window.isInFront = true
        try await app.showPhotos(200)
        try app.scrollGrid(to: 1_330)
        await app.settle()
        var withMenu: [[Int: NSRect]] = [try app.photoFrames()]
        for _ in 1...2 {
            let (menu, item) = try app.panelMenu()
            menu.performActionForItem(at: item)
            await app.settle()
            withMenu.append(try app.photoFrames())
        }
        try #require(withMenu[0] != withMenu[1] && withMenu[0] == withMenu[2])

        try await app.clickPanelButton()
        #expect(model.showsRightPanel)
        #expect(try app.gridFrame().maxX == 959)
        #expect(try app.photoFrames() == withMenu[1])
        let (menu, item) = try app.panelMenu()
        #expect(menu.items[item].title == hide)
        try await app.clickPanelButton()
        #expect(!model.showsRightPanel)
        #expect(try app.gridFrame().maxX == 1_200)
        #expect(try app.photoFrames() == withMenu[0])
    }

    @Test func theButtonSaysWhatItDoesAndWhetherThePanelIsShown() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model)
        defer { app.close() }
        for (name, state) in [(show, "Hidden"), (hide, "Shown"), (show, "Hidden")] {
            #expect(try app.text("accessibilityLabel") == name)
            #expect(try app.text("accessibilityValue") == state)
            #expect(try app.text("accessibilityHelp") == "\(name) (F8)", "its tooltip")
            model.toggleRightPanel()
            await app.settle()
        }
    }

    @Test(.likeOnTheMaintainersMac) func theButtonLeavesTheKeyboardWhereItIs() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        app.window.isInFront = true
        for view in [try app.grid(), try app.folderTree()] as [NSView] {
            try #require(app.window.makeFirstResponder(view))
            for time in 1...2 {
                try await app.clickPanelButton()
                app.expectKeyboard(in: view, "\(time)")
            }
        }
        // In a panel that goes away, no key would do anything.
        try await app.clickPanelButton()
        try #require(app.window.makeFirstResponder(try app.panelLists()[0]))
        try await app.clickPanelButton()
        try #require(!model.showsRightPanel)
        app.expectKeyboard(in: try app.grid(), "after the panel had it")
    }

    /// Next to the widest sidebar, with every button that the index can suggest.
    @Test(.likeOnTheMaintainersMac) func theButtonHasItsPlaceAtTheEndOfTheSmallestWindow() async throws {
        let models: [(String, AppModel)] = [
            ("idle", PreviewFixtures.makeModel()),
            ("nothing left", PreviewFixtures.makeModel(includePartialFolders: false)),
            ("indexing", PreviewFixtures.makeIndexingModel()),
            ("paused", PreviewFixtures.makeNotIndexedModel(job: .interrupted)),
            ("no volume", PreviewFixtures.makeNotIndexedModel(volume: .unavailable)),
            ("with problems", PreviewFixtures.makeFailedFoldersModel(folderCount: 1_234)),
        ]
        for (name, model) in models {
            let app = await HostedApp(model)
            defer { app.close() }
            try app.splitView().setPosition(1_000, ofDividerAt: 0)
            await app.settle()
            try #require(try app.folderPaneWidth() == 300)
            let hidden = try app.framesInToolbar()
            // With the two halves of the switch.
            #expect(hidden.count == (model.libraryStatus?.button == nil ? 6 : 7), "\(name): \(hidden.keys)")
            let button = try #require(hidden["Right Panel"], "\(name)")
            #expect(button.maxX == HostedApp.smallest.width - 8, "\(name)")
            let details = try #require(hidden["Index Details"], "\(name)")
            #expect(details.maxX < button.minX && details.size == button.size, "\(name)")
            // On a piece of glass of its own, as the details are.
            let more = try #require(hidden["More Index Actions"], "\(name)")
            #expect(button.minX - details.maxX == details.minX - more.maxX, "\(name)")
            model.toggleRightPanel()
            await app.settle()
            #expect(try app.framesInToolbar() == hidden, "\(name): the panel moves nothing")
            // The line before the panel goes up to the edge of the window, between two buttons.
            let line = try app.photoColumn().end
            for item in try #require(app.window.toolbar).items {
                guard let view = item.view else { continue }
                let frame = view.convert(view.bounds, to: nil)
                #expect(frame.maxX <= line || frame.minX > line, "\(name): \(frame) and \(line)")
            }
            let overflow = try #require(app.window.toolbar).items
                .filter { !$0.isVisible && !$0.itemIdentifier.rawValue.contains("splitViewSeparator") }
            #expect(overflow.map(\.itemIdentifier.rawValue) == [], "\(name)")
        }
    }
}
#endif
