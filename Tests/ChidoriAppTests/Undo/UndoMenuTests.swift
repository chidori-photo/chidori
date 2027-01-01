// Scenarios: features/labeling/undo.feature (@ui)
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let undo = NSSelectorFromString("undo:")
private let redo = NSSelectorFromString("redo:")

@MainActor
private extension HostedApp {
    /// The title that the window gives the Edit menu's Undo or Redo, or nil if it
    /// disables the item.
    func menuTitle(_ action: Selector) throws -> String? {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "z")
        let validation = try #require(window as AnyObject as? any NSMenuItemValidation)
        return validation.validateMenuItem(item) ? item.title : nil
    }

    /// Chooses Undo or Redo, as the menu does.
    func choose(_ action: Selector) async {
        window.perform(action, with: nil)
        await model.newestChange?.value
        await settle()
    }

    func label(_ name: String) throws -> ChidoriDomain.Label? {
        try #require(model.folderContents?.items.first { $0.displayName == name }).colorLabel
    }

    static func labeling(_ names: [String]) async throws -> HostedApp {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        for name in names {
            try await app.select(name)
            await app.model.setSelectedItemLabel(.purple)
        }
        await app.settle()
        return app
    }
}

extension WindowTests {
    @Test func theEditMenuUndoesAndRedoesPhotos() async throws {
        let app = try await HostedApp.labeling([])
        defer { app.close() }
        #expect(try app.menuTitle(undo) == nil)
        #expect(try app.menuTitle(redo) == nil)
        try await app.select("beach.jpg")
        let before = try app.label("beach.jpg")
        await app.model.setSelectedItemLabel(.purple)
        await app.model.setSelectedItemLabel(nil)
        await app.settle()
        #expect(try app.menuTitle(undo) == "Undo Remove Label")
        #expect(try app.menuTitle(redo) == nil)

        await app.choose(undo)
        #expect(try app.label("beach.jpg") == .purple)
        #expect(try app.menuTitle(undo) == "Undo Set Purple Label")
        #expect(try app.menuTitle(redo) == "Redo Remove Label")

        // Without the keyboard on the photos it works too.
        app.window.makeFirstResponder(nil)
        await app.choose(undo)
        #expect(try app.label("beach.jpg") == before)
        #expect(try app.menuTitle(undo) == nil)
        #expect(try app.menuTitle(redo) == "Redo Set Purple Label")

        await app.choose(redo)
        #expect(try app.label("beach.jpg") == .purple)
        #expect(try app.menuTitle(undo) == "Undo Set Purple Label")
        #expect(try app.menuTitle(redo) == "Redo Remove Label")
    }

    /// features/collections/undo-collections.feature
    @Test func theEditMenuUndoesADeletedSmartCollection() async throws {
        let app = try await HostedApp.labeling(["beach.jpg"])
        defer { app.close() }
        let italy = try app.model.addCollection("Italy")
        await app.model.readCollections()
        app.model.delete(try #require(app.model.collections.collection(italy)))
        await app.model.newestChange?.value
        await app.settle()
        #expect(app.model.collectionRows.isEmpty)
        #expect(try app.menuTitle(undo) == "Undo Delete Smart Collection")
        await app.choose(undo)
        #expect(app.model.collectionRows == ["Italy"])
        #expect(try app.label("beach.jpg") == .purple)
        #expect(try app.menuTitle(undo) == "Undo Set Purple Label")
        #expect(try app.menuTitle(redo) == "Redo Delete Smart Collection")
    }

    @Test func undoBelongsToTheTextThatITypeIn() async throws {
        let app = try await HostedApp.labeling(["beach.jpg", "sunset.jpg"])
        defer { app.close() }
        await app.choose(undo)
        try #require(try app.menuTitle(undo) == "Undo Set Purple Label")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        app.window.makeFirstResponder(field)
        // Nothing is typed yet, so there is nothing to undo.
        #expect(try app.menuTitle(undo) == nil)
        #expect(try app.menuTitle(redo) == nil)

        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("Rome", replacementRange: NSRange(location: 0, length: 0))
        #expect(try app.menuTitle(undo) == "Undo Typing")
        // A change that ends meanwhile doesn't take the menu away from the text.
        await app.model.setSelectedItemLabel(nil)
        await app.settle()
        await app.choose(undo)
        #expect(editor.string.isEmpty)
        #expect(try app.menuTitle(undo) == nil)
        await app.choose(undo)
        #expect(try app.label("beach.jpg") == .purple)

        app.window.makeFirstResponder(try app.grid())
        #expect(try app.menuTitle(undo)?.hasSuffix("Label") == true)
    }

    @Test func holdingTheKeyUndoesOneChange() async throws {
        let app = try await HostedApp.labeling(["beach.jpg", "sunset.jpg"])
        defer { app.close() }
        let view = try #require(app.views(PhotoUndoView.self).first)
        for isRepeat in [false, true, true] {
            view.perform(.undo, event: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: app.window.windowNumber, context: nil, characters: "z",
                charactersIgnoringModifiers: "z", isARepeat: isRepeat, keyCode: 6)))
        }
        await app.model.newestChange?.value
        await app.settle()
        #expect(try app.label("beach.jpg") == .purple)
        #expect(try app.menuTitle(undo) == "Undo Set Purple Label")
        #expect(try app.menuTitle(redo) == "Redo Set Purple Label")
    }

    @Test func theMenuStaysRightWhenAHeldKeyDoesNothing() async throws {
        let app = try await HostedApp.labeling(["beach.jpg"])
        defer { app.close() }
        let view = try #require(app.views(PhotoUndoView.self).first)
        // As if the menu item had just used up its entry.
        app.window.undoManager?.removeAllActions()
        view.perform(.undo, event: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: "z",
            charactersIgnoringModifiers: "z", isARepeat: true, keyCode: 6)))
        await app.settle()
        #expect(try app.menuTitle(undo) == "Undo Set Purple Label")
        // Without the photos there is nothing to undo.
        view.removeFromSuperview()
        #expect(try app.menuTitle(undo) == nil)
    }

    @Test func undoLeavesTheGridWhereItIs() async throws {
        let browser = try await ShuffledBrowser(order: .filename)
        defer { browser.remove() }
        let app = await HostedApp(browser.model)
        defer { app.close() }
        // The first photo is out of view then, but the filmstrip shows it.
        browser.model.selectItem(browser.shown[0])
        await waitUntil { browser.model.selectedItem != nil }
        await browser.model.setSelectedItemLabel(.red)
        try await app.scrollGrid(toEnd: true)
        await waitUntil { browser.model.pendingItemLoads.isEmpty }
        let before = try app.photosInView()
        try #require(before.range.lowerBound > 0)
        await app.choose(undo)
        #expect(try app.photosInView() == before)
        #expect(browser.model.selectedItemID == browser.shown[0])
        #expect(browser.model.undoReport?.isShown == false)
    }

    @Test func thePanelShowsTheKeywordsAfterAnUndo() async throws {
        let app = try await HostedApp.labeling([])
        defer { app.close() }
        let model = app.model
        let environment = try #require(model.environment)
        model.showsRightPanel = true
        let item = try #require(model.folderContents?.items.first { $0.displayName == "beach.jpg" })
        let paths = try KeywordPath.list(in: "Undone")
        let path = try #require(paths.first)
        _ = try await model.makeChange(using: environment) {
            try $0.addKeywords([.new(path, inside: nil)], to: [item])
        }
        try await app.select("beach.jpg")
        func shows() -> Bool? { model.shownKeywords?.entries?.contains { $0.path == "Undone" } }
        await waitUntil { shows() != nil }
        try #require(shows() == true)
        await app.settle()
        #expect(try app.menuTitle(undo) == "Undo Add Keyword")
        await app.choose(undo)
        await waitUntil { shows() == false }
        await app.choose(redo)
        await waitUntil { shows() == true }
    }

    @Test func theWindowShowsTheMessageAboutAnUndo() async throws {
        let app = try await HostedApp.labeling(["beach.jpg"])
        defer { app.close() }
        app.model.visibleItemIDsByView.removeAll()
        await app.choose(undo)
        #expect(try app.buttons().keys.contains("Dismiss Undo Message"))
        try await app.pressButton("Dismiss Undo Message")
        #expect(try !app.buttons().keys.contains("Dismiss Undo Message"))
    }
}
#endif
