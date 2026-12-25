// Scenarios: features/labeling/keyword-context-menu.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let twoPhotos = ["beach.jpg", "sunset.jpg"]
private let rome = "Italy > Rome"

/// Where a keyword is shown.
enum KeywordPlace: CaseIterable {
    case list, keywording, recent, filterBar

    /// The name of a button there that belongs to Rome alone.
    var button: String {
        switch self {
        case .list: "Filter by \(rome)"
        case .keywording: "Remove \(rome)"
        case .recent: "Add \(rome)"
        case .filterBar: "Remove \(rome) from the filter"
        }
    }
}

enum WayToTheMenu: CaseIterable {
    case mouse, voiceOver
}

@MainActor
private extension HostedApp {
    func button(_ name: String) throws -> NSObject? {
        func find(_ element: NSObject) -> NSObject? {
            guard element.responds(to: Selector(("accessibilityRole"))) else { return nil }
            if element.value(forKey: "accessibilityRole") as? String == "AXButton",
               element.value(forKey: "accessibilityLabel") as? String == name {
                return element
            }
            return (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(find).first
        }
        // The panel's list doesn't hand on what is in its rows.
        return try panelElementsIfShown().compactMap(find).first ?? window.contentView.flatMap(find)
    }

    private func panelElementsIfShown() throws -> [NSObject] { model.showsRightPanel ? try panelElements() : [] }

    /// The menu that opens at this button, or nil if none does or there is no such button.
    func contextMenu(at name: String, by way: WayToTheMenu = .mouse) throws -> NSMenu? {
        guard let button = try button(name) else {
            return nil
        }
        let menu: NSMenu?
        switch way {
        case .mouse:
            let frame = window.convertFromScreen(try #require(button.value(forKey: "accessibilityFrame") as? NSRect))
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: frame.midX, y: frame.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
            // As AppKit does: the view under the pointer, or else the next one around it.
            let views = sequence(first: window.contentView?.superview?.hitTest(event.locationInWindow)) { $0?.superview }
            menu = views.lazy.prefix { $0 != nil }.compactMap { $0?.menu(for: event) }.first
        case .voiceOver:
            menu = try menuOpened { _ = button.perform(#selector(NSAccessibilityProtocol.accessibilityPerformShowMenu)) }
        }
        menu?.update()
        return menu
    }

    /// Catches the menu that macOS is about to open. An open one would hold up the main thread
    /// until somebody closes it.
    private func menuOpened(by action: () -> Void) throws -> NSMenu? {
        let method = try #require(class_getClassMethod(NSMenu.self, #selector(NSMenu.popUpContextMenu(_:with:for:))))
        var opened: NSMenu?
        let catcher: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, _, _ in opened = menu }
        let original = method_setImplementation(method, imp_implementationWithBlock(catcher))
        defer { method_setImplementation(method, original) }
        action()
        return opened
    }

    func menuTitles(at name: String) throws -> [String] {
        try contextMenu(at: name).map { ChidoriAppTests.menuTitles($0) } ?? []
    }

    func choose(_ title: String, at name: String) throws {
        try choose(title, in: try #require(try contextMenu(at: name), "\(name)"))
    }

    /// Also of a menu that has been open for a while.
    func choose(_ title: String, in menu: NSMenu) throws {
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "\(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }
}

/// Both photos have Family and Rome, and are the only ones that the filter by both shows.
@MainActor
private func openApp(showsPanel: Bool = true, adding keywords: String? = nil) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    if let keywords { try model.createKeywords(keywords) }
    await model.readKeywordTree()
    try model.select(twoPhotos)
    let ids = [try model.keywordID("Family"), try model.keywordID(rome)]
    model.changeSelectedKeyword(.add(ids.map(KeywordChoice.existing)))
    await model.newestChange?.value
    model.recentKeywordIDs = ids
    model.heldRecentKeywords = nil
    model.expandsKeywordList = true
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    model.filtering.showsBar = true
    model.showsRightPanel = showsPanel
    let app = await HostedApp(model, size: NSSize(width: 1_300, height: 1_000))
    await model.filter(keywords: Set(ids))
    try #require(model.selection.count == 2)
    if showsPanel { await waitUntil { model.keywordList.marks?.photoCount == 2 } }
    await app.settle()
    return app
}

extension WindowTests {
    @Test(arguments: KeywordPlace.allCases, WayToTheMenu.allCases)
    func aKeywordHasTheSameMenuInAllPlaces(place: KeywordPlace, way: WayToTheMenu) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.keywordList.highlighted = try model.keywordID("Family")
        await app.settle()
        let (keywords, selection) = (try model.savedKeywords(of: twoPhotos), model.selection)
        let menu = try #require(try app.contextMenu(at: place.button, by: way))
        #expect(menuTitles(menu) == [
            "Show Only Photos with “Rome”", "Remove “Rome” from 2 Photos", "-", "Rename “Rome”…", "-", "Delete “Rome”…",
        ])
        #expect(menu.items.allSatisfy { $0.isEnabled || $0.isSeparatorItem })
        await model.newestChange?.value
        await app.settle()
        #expect(model.keywordList.highlighted == (try model.keywordID("Family")))
        #expect(try model.savedKeywords(of: twoPhotos) == keywords)
        #expect(model.selection == selection)
    }

    /// Of a keyword that only some of them have.
    @Test func theMenuSaysHowManyPhotosGetTheKeyword() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        // Without this, the waits below would never end.
        try #require(try app.menuTitles(at: "Filter by \(rome)").contains("Remove “Rome” from 2 Photos"))
        await model.filter()
        try model.select(["beach.jpg", "harbor.jpg"])
        await waitUntil { (try? app.menuTitles(at: "Add \(rome) to All 2").contains("Add “Rome” to 2 Photos")) == true }
        try app.choose("Add “Rome” to 2 Photos", at: "Add \(rome) to All 2")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[rome]])

        try model.select(["harbor.jpg"])
        await waitUntil { (try? app.menuTitles(at: "Remove \(rome)").contains("Remove “Rome”")) == true }
        try model.select(["missing.jpg"])
        await waitUntil { (try? app.menuTitles(at: "Filter by \(rome)").contains("Add “Rome”")) == true }
    }

    /// The user can't do that while the menu is open, but a refresh of the folder can.
    /// All of the last ones have Rome too, so the title would only have another number.
    @Test(arguments: [["harbor.jpg", "forest.jpg", "beach.jpg"], ["beach.jpg"]])
    func anOpenMenuNeverChangesOtherPhotosThanItNames(others: [String]) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let menu = try #require(try app.contextMenu(at: KeywordPlace.recent.button))
        let photos = twoPhotos + ["harbor.jpg", "forest.jpg"]
        await model.filter()
        let keywords = try model.savedKeywords(of: photos)
        try model.select(others)
        await waitUntil { model.keywordList.marks?.photoCount == others.count }
        await app.settle()
        try app.choose("Remove “Rome” from 2 Photos", in: menu)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: photos) == keywords)
        #expect(model.keywordError == .notRemoved(["Rome"], .selectionChanged))
    }

    @Test(arguments: [true, false])
    func anOpenMenuNeverDoesTheOppositeForTheSamePhotos(isRemoving: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        // Otherwise a photo without Rome would no longer be there.
        await model.filter()
        let id = try model.keywordID(rome)
        let keywords = try #require(model.environment).photoKeywords
        let beach = try #require(model.folderContents?.items.first { $0.displayName == "beach.jpg" })
        /// As if something else than the menu had changed it.
        func changeElsewhere(adding: Bool) async throws {
            _ = adding ? try keywords.add([.existing(id)], to: [beach]) : try keywords.remove(id, from: [beach])
            model.keywordRevision += 1
            await waitUntil { model.keywordList.marks?.mark(of: id) == (adding ? .onAll : .onSome) }
            await app.settle()
        }
        if !isRemoving { try await changeElsewhere(adding: false) }
        let menu = try #require(try app.contextMenu(at: KeywordPlace.recent.button))
        try await changeElsewhere(adding: !isRemoving)
        let before = try model.savedKeywords(of: twoPhotos)
        try app.choose(isRemoving ? "Remove “Rome” from 2 Photos" : "Add “Rome” to 2 Photos", in: menu)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: twoPhotos) == before)
        #expect(model.keywordError == (isRemoving
            ? .notRemoved(["Rome"], .keywordsChanged) : .notAdded(["Rome"], .keywordsChanged)))
    }

    /// If the filter changes meanwhile, such as with an undo.
    @Test func anOpenMenuFiltersAsItSays() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        let (family, id) = (try model.keywordID("Family"), try model.keywordID(rome))
        let shows = try #require(try app.contextMenu(at: KeywordPlace.recent.button))
        await model.filter(keywords: [id])
        await app.settle()
        try app.choose("Show Only Photos with “Rome”", in: shows)
        #expect(model.filtering.chosen.keywordIDs == [id])

        let removes = try #require(try app.contextMenu(at: KeywordPlace.recent.button))
        await model.filter(keywords: [family, id])
        await app.settle()
        try app.choose("Remove “Rome” from the Filter", in: removes)
        #expect(model.filtering.chosen.keywordIDs == [family])
    }

    @Test func theTitlesTellKeywordsWithTheSameNameApart() async throws {
        let app = try await openApp(adding: "Georgia > Rome")
        defer { app.close() }
        let model = app.model
        for place in KeywordPlace.allCases {
            #expect(try app.menuTitles(at: place.button) == [
                "Show Only Photos with “\(rome)”", "Remove “\(rome)” from 2 Photos", "-",
                "Rename “\(rome)”…", "-", "Delete “\(rome)”…",
            ], "\(place)")
        }
        #expect(try app.menuTitles(at: "Filter by Family").contains("Rename “Family”…"))
        // The menu bar has the same titles.
        model.keywordList.highlighted = try model.keywordID(rome)
        let menuBar = menuTitles(KeywordMenuItems(model: model))
        #expect(menuBar.contains("Rename “\(rome)”…") && menuBar.contains("Delete “\(rome)”…"))
    }

    enum WhyOff: CaseIterable {
        case nothingSelected, reading, notRead, tooMany, unsupported, stillChanging
    }

    @Test(arguments: WhyOff.allCases)
    func whatIsOffForAMomentSaysWhy(why: WhyOff) async throws {
        let (model, probe) = try makeKeywordModel()
        model.expandsKeywordList = true
        model.showsRightPanel = true
        await model.readKeywordTree()
        try model.select(["beach.jpg"])
        let app = await HostedApp(model, size: NSSize(width: 1_300, height: 1_000))
        defer { app.close() }
        await waitUntil { model.keywordList.marks != nil }
        let gate = AppTestGate()
        defer { gate.open() }
        let reason: String
        switch why {
        case .nothingSelected:
            model.selectItem(nil)
            reason = "Select a photo or video first."
        case .reading:
            probe.blockNextRead(with: gate)
            try model.select(["harbor.jpg"])
            reason = "chidori is still reading the keywords of the selected photos."
        case .notRead:
            probe.setFails(true)
            try model.select(["harbor.jpg"])
            await waitUntil { model.shownKeywords != nil }
            reason = "Couldn't read the keywords."
        case .tooMany:
            model.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
            reason = KeywordText.tooMany
        case .unsupported:
            try model.select(["notes.xyz"])
            await waitUntil { model.shownKeywords != nil }
            reason = "Files that chidori can't show can't get keywords."
        case .stillChanging:
            let filter = try #require(model.probeFilter())
            await model.filter(keywords: [try model.keywordID("Family")])
            await waitUntil { model.keywordList.marks != nil }
            filter.holdNextSearch(with: gate)
            model.toggleKeyword(try model.keywordID("Italy"))
            await waitUntil { filter.searches.count == 2 }
            reason = "An earlier change to the photos isn't finished yet."
        }
        await app.settle()
        let menu = try #require(try app.contextMenu(at: "Filter by Italy"))
        #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.isEnabled) == [true, false, true, true])
        #expect(menu.items[1].toolTip == reason)
        gate.open()
        await model.newestChange?.value
    }

    /// Only the panel reads the keywords of the photos otherwise.
    @Test func theFilterBarKnowsWhatThePhotosHaveWithoutThePanel() async throws {
        let app = try await openApp(showsPanel: false)
        defer { app.close() }
        let button = KeywordPlace.filterBar.button
        // Without one, the waits below would never end.
        try #require(try app.contextMenu(at: button) != nil)
        await waitUntil { (try? app.menuTitles(at: button).contains("Remove “Rome” from 2 Photos")) == true }
        #expect(try app.contextMenu(at: button)?.items[1].isEnabled == true)
        // Also after another selection.
        try app.model.select(["sunset.jpg"])
        await waitUntil { (try? app.contextMenu(at: button)?.items[1].title) == "Remove “Rome”" }
        #expect(try app.contextMenu(at: button)?.items[1].isEnabled == true)
    }

    enum HiddenRow: CaseIterable {
        case panel, section, parent, text, popover
    }

    @Test(arguments: HiddenRow.allCases)
    func renamingShowsTheKeywordInTheList(hidden: HiddenRow) async throws {
        let app = try await openApp(showsPanel: hidden != .panel && hidden != .popover)
        defer { app.close() }
        let model = app.model
        app.window.makeFirstResponder(try app.grid())
        switch hidden {
        case .panel: break
        case .section: model.expandsKeywordList = false
        case .parent: model.keywordList.setOpen(false, try model.keywordID("Italy"))
        case .text: model.keywordList.text = "fam"
        case .popover: model.chooseFilterKeywords()
        }
        await app.settle()
        try app.choose("Rename “Rome”…", at: KeywordPlace.filterBar.button)
        await waitUntil { app.isInKeywordName }
        #expect(app.keywordNameField?.stringValue == "Rome")
        #expect(!model.filtering.isChoosingKeywords)
        for letter in "Roma\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await app.settle()
        #expect(try model.savedKeywords(of: twoPhotos) == Array(repeating: ["Family", "Italy > Roma"], count: 2))
        #expect(app.window.firstResponder === (try app.grid()))
    }

    /// The panel wasn't there to scroll to it.
    @Test func renamingFarDownTheListScrollsThere() async throws {
        let (model, _) = try makeKeywordModel()
        try model.createKeywords((1...300).map { "K\($0)" }.joined(separator: ","))
        model.expandsKeywordList = true
        await model.readKeywordTree()
        model.filtering.showsBar = true
        let app = await HostedApp(model, size: NSSize(width: 1_300, height: 800))
        defer { app.close() }
        await model.filter(keywords: [try model.keywordID("K290")])
        await app.settle()
        try app.choose("Rename “K290”…", at: "Remove K290 from the filter")
        await waitUntil { app.isInKeywordName }
        await app.settle()
        let list = try app.panelList()
        let field = try #require(app.keywordNameField)
        #expect(list.visibleRect.contains(list.convert(field.bounds, from: field)), "\(list.visibleRect) \(list.convert(field.bounds, from: field))")
    }

    /// The question is a sheet of the window, and the popover is in front of it.
    @Test func deletingAsksAlsoFromTheListForFiltering() async throws {
        let app = try await openApp()
        defer { app.close() }
        let model = app.model
        model.chooseFilterKeywords()
        await app.settle()
        try app.choose("Delete “Rome”…", at: KeywordPlace.filterBar.button)
        await model.newestChange?.value
        await waitUntil { app.window.attachedSheet != nil }
        #expect(model.keywordList.deletion?.path == rome)
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
    }
}
#endif
