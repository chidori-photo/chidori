// Scenarios: features/labeling/keyword-list.feature, features/labeling/keyword-context-menu.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The panel with the Keyword List, in a window that takes clicks. Italy is open.
@MainActor
private func openList(
    adding typed: String = "", selecting names: [String], showsKeywording: Bool = false
) async throws -> HostedApp {
    let (model, _) = try makeKeywordModel()
    if !typed.isEmpty { try model.createKeywords(typed) }
    model.expandsKeywordList = true
    model.expandsKeywording = showsKeywording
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

@MainActor
private extension AppModel {
    /// As a check that finds the file under another name. The window doesn't show that yet, so the
    /// next change to the photo is refused.
    func renameSelectedPhoto(to name: String) throws {
        let old = try #require(selectedItem)
        let folder = old.path.displayPath.split(separator: "/").dropLast().joined(separator: "/")
        let writer = try #require(environment?.catalogStore as? any CatalogWriter)
        try writer.move(old, to: old.folderID, at: "\(folder)/\(name)")
    }
}

private extension HostedApp {
    var highlightedPath: String? { model.keywordList.highlightedRow?.path }

    func click(at point: NSPoint, times: Int = 1) async throws {
        for number in 1...times {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try keywordMouseEvent(type, at: point, clickCount: number))
            }
            // Everything has moved by the time of the second click.
            await settle()
        }
    }

    /// What a right-click opens.
    func contextMenu(at point: NSPoint) throws -> NSMenu {
        let menu = try #require(try panelList().menu(for: keywordMouseEvent(.rightMouseDown, at: point)))
        menu.updateAsWhenOpening()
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
}

private extension NSMenu {
    /// Without the lines between them.
    var choices: [String] {
        items.filter { !$0.isSeparatorItem }.map { "\($0.title)\($0.isEnabled ? "" : " (off)")" }
    }
}

private let twoPhotos = ["beach.jpg", "sunset.jpg"]

extension WindowTests {
    @Test(arguments: [PlaceInKeywordRow.beforeBox, .name, .upperEdge, .lowerEdge, .end])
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

    /// ⌘⌫ and the Keywords menu would still be about it.
    @Test func noKeywordIsHighlightedInAClosedList() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        try await app.click(at: app.point(.name, of: "Family"))
        try #require(app.highlightedPath == "Family")
        try app.pressPanelTriangle(2)
        await app.settle()
        #expect(app.model.keywordList.highlighted == nil)
        app.model.expandsKeywordList = true
        await app.settle()
        #expect(app.highlightedPath == nil, "nor when it is open again")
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

    /// The field is out of view there. If the list showed all of a row that is half in view, the
    /// second click would be on another row. The box of `Z > In` is below the name of `Z`.
    ///
    /// The list must not go to the field and back either, so this also looks at whether `Z` was ever
    /// out of view.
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
        try #require(try !app.isInView("Find Keywords"))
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
    /// handled in between, and is about the row that I see.
    @Test(arguments: ["Boats is new", "K100 is gone", "K190 is gone"])
    func aClickBeforeTheListHasItsNewRowsIsAboutTheRowISee(change: String) async throws {
        let app = try await openList(
            adding: (1...300).map { "K\($0)" }.joined(separator: ","), selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        let list = try app.panelList()
        for row in [0, 200] {
            list.scrollRowToVisible(row)
            await app.settle()
        }
        try #require(try !app.isInView("Find Keywords"))
        let (point, count) = (try app.point(.name, of: "K190"), list.numberOfRows)
        let keywords = try #require(model.keywordTree).keywords
        let (name, adds) = (String(change.prefix { $0 != " " }), change.hasSuffix("new"))
        model.keywordTree = try KeywordTree(
            adds ? keywords + [Keyword(id: 9_999, parentID: nil, name: try KeywordName(name))]
                : keywords.filter { $0.name.text != name })
        try #require(list.numberOfRows == count)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            app.window.sendEvent(try app.keywordMouseEvent(type, at: point))
        }
        await app.settle()
        #expect(list.numberOfRows == count + (adds ? 1 : -1))
        #expect(app.isInKeywordList && app.highlightedPath == (name == "K190" ? nil : "K190"))
        #expect((model.keywordList.highlighted == nil) == (name == "K190"), "no key is about one that is gone")
    }

    /// AppKit would take the highlight away with a ⌘-click, although the keys are still about the keyword.
    @Test func theHighlightStaysWhereTheKeysAre() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        try await app.click(at: app.point(.name, of: "Family"))
        let list = try app.panelList()
        try #require(list.selectedRow == 0)
        let end = list.convert(list.rect(ofRow: list.numberOfRows - 1), to: nil)
        try await app.click(at: NSPoint(x: end.midX, y: end.minY - 60))
        #expect(list.selectedRow == 0 && app.highlightedPath == "Family" && app.isInKeywordList)

        let name = try app.point(.name, of: "Family")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            app.window.sendEvent(try app.keywordMouseEvent(type, at: name, modifiers: .command))
        }
        await app.settle()
        #expect(list.selectedRow == 0 && app.highlightedPath == "Family" && app.isInKeywordList)
    }

    /// Renaming a keyword while the panel is hidden shows its row right away, far below the field.
    @Test func aClickFindsAFieldThatWasNeverInView() async throws {
        let app = try await openList(
            adding: (1...300).map { "K\($0)" }.joined(separator: ","), selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        model.showsRightPanel = false
        await app.settle()
        model.startRenamingKeyword(try model.keywordID("K300"))
        await waitUntil { app.isInKeywordName }
        await app.settle()
        try #require(try !app.isInView("Find Keywords"))
        try await app.press(.escape)
        try await app.click(at: app.point(.name, of: "K299"))
        #expect(app.highlightedPath == "K299" && app.isInKeywordList)
        #expect(app.hasKeywordBox("K299"))
    }

    @Test func theButtonsOfARowHighlightNothing() async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        try await app.click(at: app.point(.box, of: "Family"))
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family"]])
        await app.settle()
        try await app.click(at: app.point(.beforeBox, of: "Italy"))
        #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy"])
        #expect(app.highlightedPath == nil && !app.isInKeywordList)

        // A box that is off does nothing at all.
        model.selectItem(nil)
        await app.settle()
        try #require(model.keywordList.marks == nil)
        try await app.click(at: app.point(.box, of: "Italy"), times: 2)
        #expect(model.keywordError == nil)
        #expect(app.highlightedPath == nil && !app.isInKeywordList)
    }

    /// macOS takes only the clicks on what it draws, which is smaller. Each click counts once.
    @Test(arguments: [PlaceInKeywordRow.box, .edgeOfBox])
    func aClickBesideTheBoxIsOneOnTheBox(place: PlaceInKeywordRow) async throws {
        let app = try await openList(selecting: ["harbor.jpg"])
        defer { app.close() }
        let model = app.model
        for keywords in [["Family"], []] {
            try await app.click(at: app.point(place, of: "Family"))
            await model.newestChange?.value
            #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [keywords])
            // A second change would say something else.
            #expect(model.spokenText?.text.contains(keywords.isEmpty ? "Removed" : "got “Family”") == true)
            await waitUntil { model.selectionKeywordsRevision == model.keywordRevision }
            await app.settle()
        }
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
        let place = NSRange(location: 1, length: 0)
        app.keywordNameField?.currentEditor()?.selectedRange = place
        try await app.click(at: NSPoint(x: frame.midX, y: frame.midY))
        #expect(app.isInKeywordName && app.highlightedPath == nil)
        #expect(app.keywordNameField?.stringValue == "a,b")
        #expect(app.keywordNameField?.currentEditor()?.selectedRange == place, "I go on typing where I was")

        try await app.click(at: app.point(.name, of: "Family"))
        #expect(app.isInKeywordList && app.highlightedPath == "Family")
        #expect(app.keywordNameField?.stringValue == "a,b")
        try await app.click(at: NSPoint(x: frame.midX, y: frame.midY))
        #expect(app.isInKeywordName && app.highlightedPath == nil)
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
            "Close Other Keywords (off)", "Close All Keywords", "Delete “Rome”…",
        ])
        #expect(try app.contextMenu(of: "Family").choices[1] == "Remove “Family” from 2 Photos", "both have it")

        try await app.choose("Add “Rome” to 2 Photos", inMenuOf: "Italy > Rome")
        #expect(try model.savedKeywords(of: twoPhotos) == Array(repeating: ["Family", "Italy > Rome"], count: 2))
        await waitUntil { (try? app.contextMenu(of: "Italy > Rome").choices[1]) == "Remove “Rome” from 2 Photos" }
        try await app.choose("Remove “Rome” from 2 Photos", inMenuOf: "Italy > Rome")
        #expect(try model.savedKeywords(of: twoPhotos) == [["Family"], ["Family"]])
        await model.takeBack(.undo).value
        await app.settle()

        // It ends the filter only if that is by nothing else.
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

    /// The highlighted keyword can be out of view then, and the menu could delete it.
    @Test func aRightClickBelowTheLastRowOpensNothing() async throws {
        let app = try await openList(selecting: twoPhotos)
        defer { app.close() }
        try await app.click(at: app.point(.name, of: "Italy > Rome"))
        try #require(app.highlightedPath == "Italy > Rome")
        let list = try app.panelList()
        let end = list.convert(list.rect(ofRow: list.numberOfRows - 1), to: nil)
        let below = NSPoint(x: end.midX, y: end.minY - 60)
        try #require(try app.viewUnderMouse(at: below) === list)
        // macOS opens no empty menu.
        #expect(try app.menu(onRightClickAt: below)?.items.map(\.title) ?? [] == [])
        #expect(app.highlightedPath == "Italy > Rome", "the keys are still about it")
        #expect(try app.menu(onRightClickAt: app.point(.name, of: "Italy > Rome"))?.choices.count == 7)
    }

    /// The rest of the menu isn't about the photos.
    @Test func theContextMenuCannotAddWhileTheBoxIsOff() async throws {
        let app = try await openList(selecting: [])
        defer { app.close() }
        let model = app.model
        let off = [
            "Show Only Photos with “Rome”", "Add “Rome” (off)", "Rename “Rome”…", "Move “Rome”…",
            "Close Other Keywords (off)", "Close All Keywords", "Delete “Rome”…",
        ]
        // Without these, the waits below would never end.
        try #require(try app.contextMenu(of: "Italy > Rome").choices == off)

        // While the photos of a refused change are read again.
        try await app.select("beach.jpg")
        await waitUntil { (try? app.contextMenu(of: "Family").choices[1]) == "Remove “Family”" }
        try model.renameSelectedPhoto(to: "coast.jpg")
        let store = BrowserReadProbe(base: try #require(model.environment).catalogStore)
        model.environment?.getLibraryFolders = GetLibraryFolders(store: store)
        let gate = ReadGate()
        defer { gate.release() }
        store.afterNextFolderListRead { gate.pass() }
        model.pressBox(of: try model.keywordID("Family"))
        await waitUntil { gate.didEnter }
        await app.settle()
        #expect(try app.contextMenu(of: "Family").choices[1].hasSuffix("(off)"))
        gate.release()
        await model.newestChange?.value
        #expect(model.keywordError == .notChanged(added: [], removed: ["Family"], .itemMoved))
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

// MARK: - The list stays under the pointer

private let manyKeywords = (100...399).map { "K\($0)" }

/// Where a list is, each time that this changes. It never asks the list for a row, because AppKit
/// tells about most changes while it is laying out.
@MainActor
private final class Places {
    private(set) var changes: [String] = []
    private let place: () -> [CGFloat]
    private var last: [CGFloat]

    init(of place: @escaping () -> [CGFloat]) {
        self.place = place
        last = place()
    }

    func note() {
        let now = place()
        // AppKit guesses how high rows are that were never in view, and corrects the place of the
        // list by a tiny part of a pixel once it knows.
        if zip(now, last).contains(where: { abs($0 - $1) >= 0.25 }) { changes.append("\(last) to \(now)") }
        last = now
    }
}

private extension HostedApp {
    /// Scrolls the list so that this keyword is in the middle of what is in view.
    func scrollList(to path: String) async throws {
        let list = try panelList()
        let index = try #require(model.keywordList.rows.firstIndex { $0.path == path })
        // Twice, because AppKit guesses how high rows are that were never in view.
        for _ in 1...2 {
            let row = list.rect(ofRow: list.numberOfRows - model.keywordList.rows.count + index)
            let clip = try #require(list.enclosingScrollView?.contentView)
            clip.scroll(to: NSPoint(x: 0, y: row.midY - clip.bounds.height / 2))
            list.enclosingScrollView?.reflectScrolledClipView(clip)
            await settle()
        }
    }

    /// What happened to the place of the list, its height or how far it is scrolled, also if that was
    /// only for a moment.
    func changesOfList(while change: () async throws -> Void) async throws -> [String] {
        let list = try panelList()
        let clip = try #require(list.enclosingScrollView?.contentView)
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        list.postsFrameChangedNotifications = true
        let places = Places { [clip.bounds.minY, clip.convert(clip.bounds, to: nil).maxY, clip.bounds.height, list.frame.height] }
        let observers = [(NSView.boundsDidChangeNotification, clip), (NSView.frameDidChangeNotification, clip),
                         (NSView.frameDidChangeNotification, list as NSView)].map { name, view in
            NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { _ in
                // AppKit lays out on the main thread only.
                MainActor.assumeIsolated { places.note() }
            }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        try await change()
        places.note()
        return places.changes
    }
}

extension WindowTests {
    /// Each tick gives Keywording a row more. The second click is where the next box was before.
    @Test(arguments: [false, true])
    func iTickNeighborsWithoutLookingAgain(reducesMotion: Bool) async throws {
        let app = try await openList(
            adding: manyKeywords.joined(separator: ","), selecting: ["harbor.jpg"], showsKeywording: true)
        defer { app.close() }
        await app.setReduceMotion(reducesMotion)
        let model = app.model
        try await app.scrollList(to: "K250")
        let boxes = try ["K250", "K251", "K252"].map { try app.point(.box, of: $0) }
        let changes = try await app.changesOfList {
            for box in boxes {
                try await app.click(at: box)
                await model.newestChange?.value
                // The panel has read what the photo has now.
                await waitUntil { model.selectionKeywordsRevision == model.keywordRevision }
                await app.settle()
            }
        }
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["K250", "K251", "K252"]])
        #expect(changes == [], "not even for a moment")
        for (path, box) in zip(["K250", "K251", "K252"], boxes) {
            #expect(try app.point(.box, of: path) == box, "\(path)")
        }
    }

    @Test func theListStaysWhenIGoToAPhotoWithMoreOrFewerKeywords() async throws {
        // missing.jpg has them all.
        let app = try await openList(
            adding: manyKeywords.joined(separator: ","), selecting: ["harbor.jpg"], showsKeywording: true)
        defer { app.close() }
        let model = app.model
        try await app.scrollList(to: "K250")
        let box = try app.point(.box, of: "K250")
        for (name, count) in [("beach.jpg", 2), ("missing.jpg", manyKeywords.count), ("harbor.jpg", 0), ("sunset.jpg", 1)] {
            try await app.select(name)
            await waitUntil { model.shownKeywords?.entries?.count == count }
            await app.settle()
            #expect(try app.point(.box, of: "K250") == box, "\(name)")
        }
        // Nor do the recent keywords move it, which come and go with the selection.
        await model.addKeywords("K101, K102, K103")
        try await app.select("beach.jpg")
        await waitUntil { (try? app.panelTexts().contains("Add K103")) == true }
        await app.settle()
        #expect(try app.point(.box, of: "K250") == box)
    }

    @Test func iSeeKeywordingGrowAtTheTopOfThePanel() async throws {
        let app = try await openList(
            adding: manyKeywords.joined(separator: ","), selecting: ["harbor.jpg"], showsKeywording: true)
        defer { app.close() }
        let model = app.model
        for path in ["Family", "K100", "K101"] {
            try await app.click(at: app.point(.box, of: path))
            await model.newestChange?.value
            await waitUntil { (try? app.panelTexts().contains("Remove \(path)")) == true }
            await app.settle()
            #expect(try app.isInView("Remove \(path)"), "\(path)")
            #expect(try app.isInView(path, in: app.panelList()), "\(path)")
        }
    }

    /// What the keyboard is about has to be in view, although Keywording has only half of the
    /// panel.
    @Test func theArrowKeysKeepWhatTheyChooseInViewInTheSmallestWindow() async throws {
        let (model, _) = try makeKeywordModel()
        try model.createKeywords(manyKeywords.joined(separator: ","))
        model.showsRightPanel = true
        model.expandsKeywordList = true
        let app = await HostedApp(model, size: HostedApp.smallest)
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        try app.pressAnywhere("K")
        await waitUntil { model.keywordSuggestions?.options.count == 8 }
        await app.settle()
        let above = try #require(app.panelLists().first)
        let options = try #require(model.keywordSuggestions?.options.map(\.path))
        for path in options {
            try await app.press(.down)
            try #require(model.keywordEntry.highlighted?.path == path)
            #expect(try app.isInView(path, in: above), "\(path)")
        }
        for _ in options { try await app.press(.up) }
        try #require(model.keywordEntry.highlighted == nil)
        #expect(try app.isInView("Add Keywords", in: above), "I see where I type")

        // With an empty field, they go through the keywords of the photo, of which it has 300.
        model.keywordEntry.text = ""
        try model.select(["missing.jpg"])
        await waitUntil { model.shownKeywords?.entries?.count == manyKeywords.count }
        for path in manyKeywords.prefix(12) {
            try await app.press(.down)
            try #require(model.highlightedKeyword?.path == path)
            #expect(try app.isInView("Remove \(path)", in: above), "\(path)")
        }
        #expect(app.isInKeywordField)

        // A name in several places is a question, with as many answers as there are suggestions.
        try model.createKeywords((1...8).map { "Place \($0) > Twin" }.joined(separator: ","))
        try model.select(["harbor.jpg"])
        await model.addKeywords("Twin")
        await app.settle()
        let answers = try #require(model.keywordQuestions?.current?.options)
        try #require(answers.count == 8)
        for answer in answers {
            try await app.press(.down)
            try #require(model.keywordQuestions?.highlighted == answer)
            #expect(try app.isInView(KeywordText.spoken(answer), in: above), "\(answer.path)")
        }
    }

    @Test func eachSectionHasRoomInTheSmallestWindow() async throws {
        let (model, _) = try makeKeywordModel()
        try model.createKeywords(manyKeywords.joined(separator: ","))
        model.showsRightPanel = true
        model.expandsKeywordList = true
        let app = await HostedApp(model, size: HostedApp.smallest)
        defer { app.close() }
        try await app.select("harbor.jpg")
        await waitUntil { app.hasKeywordBox("K102") }
        await app.settle()
        // Without scrolling, whatever is above the list.
        for name in ["Keywording", "Add Keywords", "Keyword List", "Find Keywords", "Family", "K100"] {
            #expect(try app.isInView(name), "\(name)")
        }
        // Closed, only its heading is there, and the others have its room.
        func heightAbove() throws -> CGFloat { try #require(app.panelLists().first?.enclosingScrollView).frame.height }
        let half = try heightAbove()
        model.expandsKeywordList = false
        await app.settle()
        #expect(try heightAbove() > half * 1.5)
        #expect(try app.isInView("Keyword List") && !app.hasKeywordBox("Family"))
        #expect(try app.isInView("Recent Keywords"))
        // And if only the list is open, it has the room of the others.
        model.expandsKeywordList = true
        await app.settle()
        let height = try #require(app.panelList().enclosingScrollView).frame.height
        model.expandsKeywording = false
        model.expandsRecentKeywords = false
        await app.settle()
        #expect(try #require(app.panelList().enclosingScrollView).frame.height > height * 1.5)
        #expect(try app.panelHeadings().map(\.name) == ["Keywording", "Recent Keywords", "Keyword List"])
        for name in ["Keywording", "Recent Keywords", "Keyword List", "Find Keywords"] {
            #expect(try app.isInView(name), "\(name)")
        }
    }
}
#endif
