// Scenarios: features/labeling/keyword-list.feature, features/labeling/keyword-context-menu.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// The panel with the Keyword List, in a window that takes clicks. Italy is open.
@MainActor
private func openList(adding typed: String = "", selecting names: [String]) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    if !typed.isEmpty { try model.createKeywords(typed) }
    model.expandsKeywordList = true
    model.expandsKeywording = false
    model.showsRightPanel = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    try model.select(names)
    let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
    await app.openForClicks()
    await waitUntil { names.isEmpty || model.keywordList.marks != nil }
    await app.settle()
    app.window.makeFirstResponder(try app.grid())
    return app
}

/// Where in the row of a keyword.
enum PlaceInKeywordRow {
    case beforeBox, box, name, upperEdge, lowerEdge, beforeArrow, arrow
}

private extension HostedApp {
    /// macOS hands clicks to SwiftUI's gestures only in an open window. This one is far away
    /// from every screen.
    func openForClicks() async {
        window.isInFront = true
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.openUnseen()
        await settle()
    }

    var highlightedPath: String? { model.keywordList.highlightedRow?.path }

    /// Where a control of the panel is in the window.
    func frameInPanel(_ name: String) throws -> NSRect {
        // The list keeps views of rows that are gone for a while.
        let list = try panelList()
        let frames = try panelElements().filter { $0.value(forKey: "accessibilityLabel") as? String == name }
            .compactMap { $0.value(forKey: "accessibilityFrame") as? NSRect }.map(window.convertFromScreen)
        return try #require(frames.first { list.convert(list.visibleRect, to: nil).intersects($0) }, "\(name)")
    }

    func point(_ place: PlaceInKeywordRow, of path: String) throws -> NSPoint {
        let box = try frameInPanel(path)
        let arrow = try frameInPanel("Filter by \(path)")
        let x = switch place {
        case .beforeBox: box.minX - 8
        case .box: box.midX
        case .name, .upperEdge, .lowerEdge: box.maxX + 8
        case .beforeArrow: arrow.minX - 8
        case .arrow: arrow.midX
        }
        let list = try panelList()
        let row = list.convert(list.rect(ofRow: list.row(at: list.convert(box, from: nil).origin)), to: nil)
        let y = switch place {
        case .upperEdge: row.maxY - 0.5
        case .lowerEdge: row.minY + 0.5
        default: box.midY
        }
        return NSPoint(x: x, y: y)
    }

    func click(at point: NSPoint, times: Int = 1) async throws {
        for number in 1...times {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try mouseEvent(type, at: point, clickCount: number))
            }
            // Everything has moved by the time of the second click.
            await settle()
        }
    }

    /// What a right-click opens.
    func contextMenu(at point: NSPoint) throws -> NSMenu {
        let menu = try #require(try panelList().menu(for: mouseEvent(.rightMouseDown, at: point)))
        menu.update()
        return menu
    }

    func contextMenu(of path: String) throws -> NSMenu {
        try contextMenu(at: point(.name, of: path))
    }

    /// Opens the menu again and chooses this.
    func choose(_ title: String, inMenuOf path: String) async throws {
        let menu = try contextMenu(of: path)
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "\(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
        await model.newestChange?.value
        await settle()
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0 : 1))
    }
}

private extension NSMenu {
    /// Without the lines between them.
    var choices: [String] {
        items.filter { !$0.isSeparatorItem }.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }
    }
}

private let twoPhotos = ["beach.jpg", "sunset.jpg"]

extension WindowTests {
    @Test(arguments: [PlaceInKeywordRow.beforeBox, .name, .upperEdge, .lowerEdge, .beforeArrow])
    func aClickBesideTheButtonsHighlightsTheKeyword(place: PlaceInKeywordRow) async throws {
        let app = try await openList(selecting: twoPhotos)
        defer { app.close() }
        let model = app.model
        let (keywords, selection) = (try model.savedKeywords(of: twoPhotos), model.selection)
        try await app.click(at: app.point(place, of: "Italy > Rome"))
        #expect(app.highlightedPath == "Italy > Rome")
        #expect(app.isInKeywordList)
        #expect(model.spokenText?.text == "Italy > Rome, On 1 of 2 photos and videos, 3 of 3")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: twoPhotos) == keywords)
        #expect(model.selection == selection)
        #expect(model.filtering.chosen.isEmpty)

        try await app.press(.escape)
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(app.highlightedPath == nil)
        #expect(model.selection == selection)
    }

    @Test func theKeysAreAboutTheKeywordThatIClickedOn() async throws {
        let app = try await openList(selecting: twoPhotos)
        defer { app.close() }
        let model = app.model
        try await app.click(at: app.point(.name, of: "Family"))
        try await app.click(at: app.point(.name, of: "Italy"))
        try await app.press(.down)
        try #require(app.highlightedPath == "Italy > Rome")
        try await app.click(at: app.point(.name, of: "Italy"))
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: twoPhotos).allSatisfy { $0.contains("Italy") })

        try app.chooseInKeywordMenu("Rename “Italy”…")
        await waitUntil { app.isInKeywordName }
        #expect(app.keywordNameField?.stringValue == "Italy")
        try await app.press(.escape)
        await waitUntil { app.isInKeywordList }
        try await app.press(.delete, .command)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy")
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
    }

    /// The list can change before the click is handled, for example when another keyword gets
    /// its new name. Return must not be about a keyword that nobody sees.
    @Test func aClickOnANameThatIsGoneByThenHighlightsNothing() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        let before = try model.savedKeywords(of: ["harbor.jpg"])
        try await app.click(at: app.point(.name, of: "Family"))
        try #require(app.highlightedPath == "Family")

        model.clickOnKeyword(try model.keywordID("Italy > Rome"))
        model.keywordList.setOpen(false, try model.keywordID("Italy"))
        await app.settle()
        #expect(model.keywordList.highlighted == nil)
        #expect(app.isInKeywordList)
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == before)
    }

    @Test func aClickOnANameKeepsTheTextThatNarrowsTheList() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        await app.settle()
        try await app.click(at: app.point(.name, of: "Italy > Rome"))
        #expect(app.highlightedPath == "Italy > Rome" && app.isInKeywordList)
        #expect(model.keywordList.text == "rom" && app.keywordListField?.stringValue == "rom")
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        try await app.press(.escape)
        #expect(model.keywordList.text == "" && app.isInKeywordList)
        try await app.press(.escape)
        #expect(app.window.firstResponder === (try app.grid()))
    }

    /// The field has no view there. If the list showed all of a row that is half in view, the
    /// second click would be on another row. The box of `Z > In` is below the name of `Z`.
    ///
    /// If the list went to the field and back, `Z` could get a new view, and SwiftUI ignores the
    /// second click of a double-click on a view that didn't get the first. That happened nearly
    /// always when I went straight to the end, and rarely once the list had shown other rows. So
    /// this also looks at whether `Z` was ever out of view.
    @Test(arguments: [false, true])
    func aDoubleClickFarDownTheListMovesAndChangesNothing(afterOtherRows: Bool) async throws {
        let names = (1...300).map { "K\($0)" } + ["Z > In"]
        let app = try await openList(adding: names.joined(separator: ","), selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        model.keywordList.setOpen(true, try model.keywordID("Z"))
        await app.settle()
        let list = try app.panelList()
        let clip = try #require(list.enclosingScrollView?.contentView)
        for row in [list.numberOfRows - 1] + (afterOtherRows ? [0, 150] : []) {
            list.scrollRowToVisible(row)
            await app.settle()
        }
        // The upper half of Z is the last thing in view.
        let row = list.rect(ofRow: list.numberOfRows - 2)
        clip.scroll(to: NSPoint(x: 0, y: row.midY - clip.bounds.height))
        list.enclosingScrollView?.reflectScrolledClipView(clip)
        await app.settle()
        try #require(model.keywordList.field.field?.window == nil)
        // In the window, where the mouse is. The list can find out how high a row far above is
        // and count anew from there, and nothing in view moves.
        func placeOfZ() -> NSRect { list.convert(list.rect(ofRow: list.numberOfRows - 2), to: nil) }
        let place = placeOfZ()
        var point = list.convert(NSPoint(x: 0, y: row.minY + 3), to: nil)
        point.x = try app.point(.name, of: "Z").x
        var timesOutOfView = 0
        clip.postsBoundsChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { _ in
            // AppKit scrolls on the main thread only.
            MainActor.assumeIsolated {
                if !list.visibleRect.intersects(list.rect(ofRow: list.numberOfRows - 2)) { timesOutOfView += 1 }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await app.click(at: point, times: 2)
        #expect(app.highlightedPath == "Z" && app.isInKeywordList)
        #expect(timesOutOfView == 0)
        #expect(placeOfZ() == place)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
        // The arrow keys go on from there, and scroll again.
        try await app.press(.down)
        #expect(app.highlightedPath == "Z > In")
        #expect(list.visibleRect.contains(list.rect(ofRow: list.numberOfRows - 1).insetBy(dx: 0, dy: 1)))
    }

    /// SwiftUI gives the list its new rows a moment after the model has them. A click can be
    /// handled in between.
    @Test(arguments: [true, false])
    func aClickFindsTheFieldBeforeTheListHasItsNewRows(opens: Bool) async throws {
        let names = (1...300).map { "K\($0)" } + (1...50).map { "Z > In\($0)" }
        let app = try await openList(adding: names.joined(separator: ","), selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        let parent = try model.keywordID("Z")
        model.keywordList.setOpen(!opens, parent)
        await app.settle()
        let list = try app.panelList()
        for row in [0, 200] {
            list.scrollRowToVisible(row)
            await app.settle()
        }
        try #require(model.keywordList.field.field?.window == nil)
        let count = list.numberOfRows
        model.keywordList.setOpen(opens, parent)
        try #require(list.numberOfRows == count)
        #expect(model.keywordList.field.takeKeyboard(
            rowsBelow: model.keywordList.rows.count, inListOf: model.keywordField))
        await app.settle()
        #expect(app.isInKeywordList)
    }

    /// Keywording has so many keywords that the list begins below the window, and the user
    /// drags the scroll bar past its field.
    @Test func aClickFindsAFieldThatWasNeverInView() async throws {
        let app = try await openList(
            adding: (1...300).map { "K\($0)" }.joined(separator: ","), selecting: ["missing.jpg"])
        defer { app.close() }
        let model = app.model
        model.showsRightPanel = false
        await app.settle()
        model.expandsKeywording = true
        await waitUntil { model.shownKeywords?.entries?.count == 300 }
        model.showsRightPanel = true
        await app.settle()
        let list = try app.panelList()
        list.scrollRowToVisible(list.numberOfRows - 1)
        await app.settle()
        try #require(model.keywordList.field.field?.window == nil)
        try await app.click(at: app.point(.name, of: "K300"))
        #expect(app.highlightedPath == "K300" && app.isInKeywordList)
        _ = try app.frameInPanel("K300")
    }

    @Test func theButtonsOfARowHighlightNothing() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        try await app.click(at: app.point(.box, of: "Family"))
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family"]])
        // The photo's new keyword has a row of its own above the list, which moves down.
        await app.settle()
        try await app.click(at: app.point(.beforeBox, of: "Italy"))
        #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy"])
        try await app.click(at: app.point(.arrow, of: "Family"))
        #expect(model.filtering.chosen.keywordIDs == [try model.keywordID("Family")])
        #expect(app.highlightedPath == nil && !app.isInKeywordList)

        // A box that is off does nothing at all.
        await model.waitForFilter()
        model.selectItem(nil)
        await app.settle()
        try #require(model.keywordList.marks == nil)
        try await app.click(at: app.point(.box, of: "Italy"), times: 2)
        #expect(app.highlightedPath == nil && !app.isInKeywordList)
    }

    /// Otherwise Return would add the keyword to my photos, and not give it the new name.
    @Test func aClickBesideTheNameThatIChangeGoesBackToIt() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        model.startRenamingKeyword(try model.keywordID("Italy > Rome"))
        await waitUntil { app.isInKeywordName }
        for letter in "a,b\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await app.settle()
        let problem = try #require(model.keywordList.renameProblem)
        let text = try #require(app.panelElements().first {
            $0.value(forKey: "accessibilityValue") as? String == problem
        }?.value(forKey: "accessibilityFrame") as? NSRect)
        let frame = app.window.convertFromScreen(text)
        try await app.click(at: NSPoint(x: frame.midX, y: frame.midY))
        #expect(app.isInKeywordName && app.highlightedPath == nil)
        #expect(app.keywordNameField?.stringValue == "a,b")

        try await app.click(at: app.point(.name, of: "Family"))
        #expect(app.isInKeywordList && app.highlightedPath == "Family")
        #expect(app.keywordNameField?.stringValue == "a,b")
    }

    @Test func theContextMenuDoesWhatTheButtonsDo() async throws {
        let app = try await openList(selecting: twoPhotos)
        defer { app.close() }
        let model = app.model
        let rome = try model.keywordID("Italy > Rome")
        // It is about the row that I click on, not about the highlighted one.
        try await app.click(at: app.point(.name, of: "Family"))
        #expect(try app.contextMenu(of: "Italy > Rome").choices == [
            "Show Only Photos with “Rome”", "Add “Rome” to 2 Photos", "Rename “Rome”…", "Move “Rome”…",
            "Delete “Rome”…",
        ])
        #expect(try app.contextMenu(of: "Family").choices[1] == "Remove “Family” from 2 Photos", "both have it")

        try await app.choose("Add “Rome” to 2 Photos", inMenuOf: "Italy > Rome")
        #expect(try model.savedKeywords(of: twoPhotos) == Array(repeating: ["Family", "Italy > Rome"], count: 2))
        await waitUntil { (try? app.contextMenu(of: "Italy > Rome").choices[1]) == "Remove “Rome” from 2 Photos" }
        try await app.choose("Remove “Rome” from 2 Photos", inMenuOf: "Italy > Rome")
        #expect(try model.savedKeywords(of: twoPhotos) == [["Family"], ["Family"]])
        await model.takeBack(.undo).value
        await app.settle()

        // It ends the filter only if that is by nothing else, as the arrow does.
        await model.filter(keywords: [rome, try model.keywordID("Family")])
        await app.settle()
        try await app.choose("Show Only Photos with “Rome”", inMenuOf: "Italy > Rome")
        #expect(model.filtering.chosen.keywordIDs == [rome])
        await model.waitForFilter()
        await app.settle()
        try await app.choose("Remove “Rome” from the Filter", inMenuOf: "Italy > Rome")
        #expect(model.filtering.chosen.isEmpty)
        await model.waitForFilter()
        #expect(app.highlightedPath == "Family")
    }

    /// The rest of the menu isn't about the photos.
    @Test func theContextMenuCannotAddWhileTheBoxIsOff() async throws {
        let app = try await openList(selecting: [])
        defer { app.close() }
        let model = app.model
        let off = [
            "Show Only Photos with “Rome”", "Add “Rome” (off)", "Rename “Rome”…", "Move “Rome”…", "Delete “Rome”…",
        ]
        // Without these, the waits below would never end.
        try #require(try app.contextMenu(of: "Italy > Rome").choices == off)

        // While a filter looks for the photos that fit after a change.
        await model.filter(keywords: [try model.keywordID("Family")])
        try await app.select("beach.jpg")
        await waitUntil { (try? app.contextMenu(of: "Family").choices[1]) == "Remove “Family”" }
        let filter = try #require(model.probeFilter())
        let search = AppTestGate()
        defer { search.open() }
        filter.holdNextSearch(with: search)
        model.toggleKeyword(try model.keywordID("Family"))
        await waitUntil { filter.searches.count == 1 }
        await app.settle()
        #expect(try app.contextMenu(of: "Family").choices[1].hasSuffix("(off)"))
        search.open()
        await model.newestChange?.value
        await waitUntil { (try? app.contextMenu(of: "Family").choices[1].hasSuffix("(off)")) == false }
    }

    /// VoiceOver calls it a search field, and macOS draws the magnifying glass in it.
    @Test func onlyTheFieldAboveTheListIsForSearching() async throws {
        let app = try await openList(selecting: [])
        defer { app.close() }
        app.model.expandsKeywording = true
        await app.settle()
        func isSearch(_ field: NSTextField?) throws -> Bool {
            try #require(field).cell?.accessibilitySubrole() == .searchField
        }
        #expect(try isSearch(app.keywordListField))
        #expect(try !isSearch(app.keywordField))

        // Its button empties it.
        let field = try #require(app.keywordListField as? NSSearchField)
        app.window.makeFirstResponder(field)
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        #expect(app.model.keywordList.text == "rom")
        let button = try #require((field.cell as? NSSearchFieldCell)?.cancelButtonCell)
        try #require(field.sendAction(button.action, to: button.target))
        #expect(app.model.keywordList.text == "" && app.isInKeywordList)
    }
}
#endif
