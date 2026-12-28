// Scenarios: features/browsing/panels.feature and
// features/thumbnails/thumbnail-size-slider.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let f6 = "\u{F709}"
private let f7 = "\u{F70A}"

@MainActor
private func openApp() async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
    try await app.showNumberedPhotos(200)
    return app
}

@MainActor
private extension HostedApp {
    func event(_ key: String, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        // macOS sets this for F6 and F7.
        let flags = [f6, f7].contains(key) ? modifiers.union(.function) : modifiers
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
    }

    /// Presses a key in the view that has the keyboard, which no menu item has.
    func type(_ key: String) async throws {
        try #require(window.firstResponder).keyDown(with: try event(key))
        await settle()
    }

    func title(ofItemWithKey key: String) throws -> String {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.keyEquivalent == key }, "no item has the key").title
    }

    /// Presses a key that a menu item has.
    func pressMenuKey(_ key: String) async throws {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        try #require(menu.performKeyEquivalent(with: try event(key)), "a menu item takes the key")
        await settle()
    }

    /// Hides or shows the sidebar, which slides.
    func toggleSidebarWithKey(photosStartAt start: CGFloat) async throws {
        try await pressMenuKey(f7)
        // The large photo has a frame around it.
        await waitUntil {
            try? self.finishSliding()
            return (try? self.photosFrame().minX).map { (start...start + 4).contains($0) } == true
        }
        await settle()
    }

    /// The area of the grid or the large photo.
    func photosFrame() throws -> NSRect {
        let view: NSView = try largePhoto ?? grid()
        let area = try #require(view.enclosingScrollView)
        return area.convert(area.bounds, to: nil)
    }

    /// Where the filmstrip is scrolled to.
    func filmstripStart() throws -> CGFloat {
        try #require(filmstrip?.enclosingScrollView).contentView.bounds.minX
    }

    func scrollFilmstrip(to x: CGFloat) async throws {
        let scrollView = try #require(filmstrip?.enclosingScrollView)
        scrollView.contentView.scroll(to: NSPoint(x: x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        await settle()
    }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func aKeyHidesTheFilmstripAndShowsItAgain(isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_003)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        let before = try app.photosFrame()
        #expect(try app.title(ofItemWithKey: f6) == "Hide Filmstrip")
        try await app.pressMenuKey(f6)
        #expect(app.filmstrip == nil)
        #expect(try app.photosFrame().height > before.height)
        #expect(try app.title(ofItemWithKey: f6) == "Show Filmstrip")
        try await app.pressMenuKey(f6)
        #expect(app.filmstrip != nil)
        #expect(try app.photosFrame() == before)
    }

    @Test(arguments: [false, true])
    func aKeyHidesTheSidebarAndShowsItAgain(isLoupe: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        #expect(try app.title(ofItemWithKey: f7) == "Hide Sidebar")
        try await app.toggleSidebarWithKey(photosStartAt: 0)
        #expect(try app.title(ofItemWithKey: f7) == "Show Sidebar")
        try await app.toggleSidebarWithKey(photosStartAt: 260)
        #expect(try app.title(ofItemWithKey: f7) == "Hide Sidebar")
    }

    /// The menu also follows the button in the toolbar.
    @Test func theMenuKnowsWhatTheButtonDid() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.toggleSidebar(photosStartAt: 0)
        #expect(try app.title(ofItemWithKey: f7) == "Show Sidebar")
    }

    @Test(arguments: [true, false])
    func hidingTheFilmstripChangesNothingElse(hasSelection: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        if hasSelection {
            app.model.selectItem(10_002)
            app.model.toggleItem(10_004)
        }
        await app.settle()
        try app.scrollGrid(to: 1_330)
        // Away from the selected photos.
        // The last place counts, not the first one.
        try await app.scrollFilmstrip(to: 3_000)
        try await app.scrollFilmstrip(to: 5_003)
        let selection = app.model.selection
        let grid = try app.photosInView()
        try await app.pressMenuKey(f6)
        try #require(app.filmstrip == nil)
        #expect(try app.photosInView().range.lowerBound == grid.range.lowerBound)
        try await app.pressMenuKey(f6)
        #expect(app.model.selection == selection)
        #expect(try app.photosInView() == grid)
        #expect(try app.filmstripStart() == 5_003)
    }

    @Test func theFilmstripKeepsItsPlaceWhenNothingIsSelectedAnymore() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        await app.settle()
        try await app.scrollFilmstrip(to: 5_003)
        try await app.pressMenuKey(f6)
        app.model.selectItem(nil)
        try await app.pressMenuKey(f6)
        #expect(try app.filmstripStart() == 5_003)
    }

    @Test(arguments: ["another photo", "another order", "since chidori opened"])
    func theFilmstripComesBackWithTheActivePhoto(change: String) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.selectItem(10_002)
        await app.settle()
        try await app.scrollFilmstrip(to: 5_003)
        if change == "since chidori opened" {
            // As when it was hidden the last time: its place waits for it.
            model.showsFilmstrip = false
            await app.settle()
            model.filmstripScrollRestore = BrowserScrollRestore(
                anchor: BrowserScrollAnchor(itemID: 10_001, offsetX: 0, offsetY: 0), token: 1_000)
        } else {
            try await app.pressMenuKey(f6)
        }
        try #require(app.filmstrip == nil)
        var position = 149
        if change == "another order" {
            let contents = try #require(model.folderContents)
            model.sortRevision += 1
            model.showFolderContents(FolderContents(
                folder: try #require(contents.folder),
                snapshot: try MediaIDSnapshot(
                    folderID: try #require(contents.folder).id, itemIDs: contents.snapshot.itemIDs.reversed()),
                items: []))
            position = 198
        } else {
            model.selectItem(10_150)
        }
        await app.settle()
        try await app.pressMenuKey(f6)
        let filmstrip = try #require(app.filmstrip)
        let cell = try app.cellFrame(ofItem: position, in: filmstrip)
        #expect(filmstrip.convert(filmstrip.visibleRect, to: nil).contains(cell))
    }

    @Test(arguments: [false, true], [f6, f7])
    func thePhotosTakeTheKeyboardOfAHiddenPanel(isLoupe: Bool, key: String) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        if isLoupe { app.model.openLoupe() }
        await app.settle()
        let panel = try key == f6 ? #require(app.filmstrip) : app.folderTree()
        try #require(app.window.makeFirstResponder(panel))
        try await app.pressMenuKey(key)
        let photos: NSView? = isLoupe ? app.largePhoto : try app.grid()
        #expect(app.window.firstResponder === photos)
    }

    @Test func hidingAPanelLeavesTheKeyboardWhereItIs() async throws {
        let app = try await openApp()
        defer { app.close() }
        let tree = try app.folderTree()
        try #require(app.window.makeFirstResponder(tree))
        try await app.pressMenuKey(f6)
        try #require(app.filmstrip == nil)
        #expect(app.window.firstResponder === tree)
    }

    @Test func theKeysOfThePanelsDoNothingWhileITypeAText() async throws {
        let app = try await openApp()
        defer { app.close() }
        var runs = 0
        SelectionMenuItems.unlessTyping(in: app.window, event: try app.event(f6)) { runs += 1 }
        #expect(runs == 1)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        app.window.makeFirstResponder(field)
        SelectionMenuItems.unlessTyping(in: app.window, event: try app.event(f6)) { runs += 1 }
        #expect(runs == 1)
        // With the mouse, the menu still works.
        SelectionMenuItems.unlessTyping(in: app.window, event: nil) { runs += 1 }
        #expect(runs == 2)
    }

    @Test func theKeysOfThePanelsDoNothingInSheetsAndOtherWindows() async throws {
        let app = try await openApp()
        defer { app.close() }
        #expect(app.model.panels?.window === app.window)
        // The settings are a window of their own, and so is every sheet.
        let settings = NSWindow()
        var runs = 0
        SelectionMenuItems.unlessTyping(in: settings, event: try app.event(f6)) { runs += 1 }
        SelectionMenuItems.unlessTyping(in: nil, event: try app.event(f6)) { runs += 1 }
        #expect(runs == 0)
        SelectionMenuItems.unlessTyping(in: app.window, event: try app.event(f6)) { runs += 1 }
        #expect(runs == 1)
    }

    @Test func plusAndMinusChangeTheThumbnailsWithoutCommand() async throws {
        let app = try await openApp()
        defer { app.close() }
        let size = app.model.gridRow.side
        app.window.makeFirstResponder(try app.grid())
        try await app.type("=")
        let larger = app.model.gridRow.side
        #expect(larger > size)
        app.window.makeFirstResponder(app.filmstrip)
        try await app.type("-")
        #expect(app.model.gridRow.side == size)
        try await app.type("-")
        #expect(app.model.gridRow.side < size)
        app.model.thumbnailSize = size

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        app.window.makeFirstResponder(field)
        try await app.type("=")
        #expect(app.model.thumbnailSize == size)
        #expect(field.currentEditor()?.string == "=")

        app.model.openLoupe()
        await app.settle()
        app.window.makeFirstResponder(app.largePhoto)
        for key in ["=", "-"] {
            try await app.type(key)
            #expect(app.model.thumbnailSize == size, "nobody would see it")
        }
    }
}

@MainActor
@Test func withoutASidebarNothingHidesIt() throws {
    let menu = NSHostingMenu(rootView: GridMenuItems(model: PreviewFixtures.makeModel()))
    menu.update()
    #expect(try !#require(menu.items.first { $0.title == "Hide Sidebar" }).isEnabled)
}

@MainActor
@Test func chidoriRemembersWhetherTheFilmstripIsHidden() throws {
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = AppModel(loupeDefaults: defaults)
    #expect(model.showsFilmstrip)
    model.showsFilmstrip = false
    #expect(!AppModel(loupeDefaults: defaults).showsFilmstrip)
    model.showsFilmstrip = true
    #expect(AppModel(loupeDefaults: defaults).showsFilmstrip)
}
#endif
