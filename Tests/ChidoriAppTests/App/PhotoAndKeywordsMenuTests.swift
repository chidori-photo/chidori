// Scenarios: features/browsing/media-item-actions.feature, features/labeling/edit-keywords.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

@MainActor
private func makeModel() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    model.expandsKeywordList = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    return model
}

/// What the popover for filtering by keywords shows, in a window of its own.
@MainActor
private func openFilter(_ model: AppModel) async -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: .titled,
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: FilterKeywordList(model: model))
    await waitUntil {
        window.layoutIfNeeded()
        return window.firstResponder is NSText
    }
    return window
}

extension WindowTests {
    @Test func thePhotoMenuIsAboutTheSelectedPhoto() throws {
        let menu = NSHostingMenu(rootView: PhotoMenuItems(model: PreviewFixtures.makeModel()))
        #expect(menuTitles(menu) == [
            "Color Label", "Rating", "-", "Go to Folder", "Reveal in Finder", "Open in External Player", "-", "Try Again",
        ])
        #expect(grayItems(menu)["Try Again"] != nil, "none has failed")
        #expect(menu.items.first?.submenu != nil)
    }

    @Test func theKeywordsMenuHasThreeGroups() async throws {
        let model = try await makeModel()
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        let first = ["Add Keywords…", "Add Keywords of Active Photo", "Add or Remove the Chosen Keyword", "Choose Keyword for Shift-K…"]
        let second = ["-", "Go to Keyword List", "Rename Keyword…", "Move Keyword…", "Delete Keyword…",
            "Close Other Keywords", "Close All Keywords"]
        #expect(menuTitles(menu) == first + second)

        let rome = try model.keywordID("Italy > Rome")
        model.chooseKeyword(.existing(rome))
        model.recentKeywordIDs = [rome]
        // SwiftUI looks for changes only after this function has paused.
        await waitUntil { menuTitles(menu).contains("Italy > Rome") }
        #expect(menuTitles(menu) == [first[0], first[1], "Add or Remove “Rome”", first[3]] + second
            // SwiftUI ends a section with a separator, also the last one.
            + ["-", "Recent Keywords", "Italy > Rome", "-"])
    }

    /// The same menu all the time, as in the menu bar.
    @Test func whatIsAboutAKeywordIsGrayUntilAKeywordIsHighlighted() async throws {
        let model = try await makeModel()
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        func shown() throws -> [NSMenuItem] {
            menu.update()
            let start = try #require(menu.items.firstIndex { $0.title == "Go to Keyword List" })
            return Array(menu.items[start...].prefix(4))
        }
        func expectGray() throws {
            let items = try shown()
            #expect(items.map(\.title) == ["Go to Keyword List", "Rename Keyword…", "Move Keyword…", "Delete Keyword…"])
            #expect(items.map(\.isEnabled) == [true, false, false, false])
            #expect(items.map(\.keyEquivalent) == ["k", "", "", ""])
        }
        try expectGray()
        for name in ["Family", "Italy"] {
            _ = model.moveInKeywordList(forward: true)
            // SwiftUI looks for changes only after this function has paused.
            await waitUntil { menuTitles(menu).contains { $0.contains("“\(name)”") } }
            let items = try shown()
            #expect(items.map(\.title) == ["Go to Keyword List", "Rename “\(name)”…", "Move “\(name)”…", "Delete “\(name)”…"])
            #expect(items.map(\.isEnabled) == [true, true, true, true])
            #expect(items.map(\.keyEquivalent) == ["k", "", "", "\u{8}"])
            #expect(items[0].keyEquivalentModifierMask == [.shift, .command])
            #expect(items.last?.keyEquivalentModifierMask == .command)
        }
        model.keywordList.highlighted = nil
        await waitUntil { !menuTitles(menu).contains { $0.contains("“Italy”") } }
        try expectGray()
    }

    enum TextPlace: CaseIterable {
        case keywordField, listField, filter
    }

    /// The menu bar is brought up to date only when macOS asks for it, so it can still have
    /// the key of a keyword that was highlighted before. That must not matter.
    @Test(arguments: TextPlace.allCases, [false, true])
    func commandDeleteDeletesTextWhileNoKeywordIsHighlighted(place: TextPlace, isOutOfDate: Bool) async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        if isOutOfDate {
            try await app.press(.down)
            menu.update()
            try #require(menu.items.contains { $0.title == "Delete “Family”…" && $0.isEnabled })
        }
        var window: NSWindow = app.window
        switch place {
        case .keywordField:
            model.goToKeywordField()
            await waitUntil { app.isInKeywordField }
        case .listField:
            break
        case .filter:
            window = await openFilter(model)
        }
        defer { if window !== app.window { window.close() } }
        for letter in "rom" { try app.pressAnywhere(String(letter), in: window) }
        let editor = try #require(window.firstResponder as? NSText)
        try #require(editor.string == "rom")
        if !isOutOfDate {
            menu.update()
        }
        try app.pressCommandDelete(with: menu, in: window)
        #expect(editor.string == "")
        await model.newestChange?.value
        #expect(model.keywordList.deletion == nil)
    }

    /// The popover is a window of its own, and the keyword is still highlighted behind it.
    @Test func commandDeleteInTheFilterIsNotAboutTheHighlightedKeyword() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        try await app.press(.down)
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        let window = await openFilter(model)
        defer { window.close() }
        for letter in "rom" { try app.pressAnywhere(String(letter), in: window) }
        try #require(model.keywordList.highlighted != nil)
        try app.pressCommandDelete(with: menu, in: window)
        #expect((window.firstResponder as? NSText)?.string == "")
        await model.newestChange?.value
        #expect(model.keywordList.deletion == nil)
    }

    /// While a menu is open, its keys don't belong to the window.
    @Test(arguments: ["Rename “Family”…", "Move “Family”…", "Delete “Family”…"])
    func returnInTheOpenMenuChoosesAnItem(title: String) async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        try await app.press(.down)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
            keyCode: HostedApp.Key.returnKey.code))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        try app.chooseInKeywordMenu(title)
        await model.newestChange?.value
        let family = try model.keywordID("Family")
        #expect(model.keywordList.renamedID == (title.hasPrefix("Rename") ? family : nil))
        #expect(model.keywordList.moving?.keywordID == (title.hasPrefix("Move") ? family : nil))
        #expect(model.keywordList.deletion?.keywordID == (title.hasPrefix("Delete") ? family : nil))
        model.keywordList.moving = nil
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
    }

    @Test func commandDeleteIsAboutTheHighlightedKeyword() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        for _ in 1...2 { try await app.press(.down) }
        menu.update()
        try app.pressCommandDelete(with: menu)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy > Rome")
        #expect(model.keywordList.text == "rom")
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
    }
}
#endif
