// Scenarios: features/browsing/selection.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The whole app with this many photos. Their IDs start at 10,001, so the first
/// photo of the grid is number 1.
@MainActor
private func openApp(
    photos: Int = 200, size: NSSize = NSSize(width: 1_440, height: 850), scrollBars: NSScroller.Style? = nil
) async throws -> HostedApp {
    let app = await HostedApp(PreviewFixtures.makeModel(), size: size, scrollBars: scrollBars)
    try await app.showPhotos(photos)
    return app
}

@MainActor
private extension HostedApp {
    var selected: [Int] { model.selection.itemIDs.map { Int($0) - 10_001 }.sorted() }
    var active: Int? { model.selection.activeID.map { Int($0) - 10_001 } }
    var both: [NSCollectionView] { get throws { [try grid(), try #require(filmstrip)] } }

    func chooseInViewMenu(_ title: String) throws {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        let item = try #require(menu.items.first { $0.title == title }, "\(title)")
        try #require(item.isEnabled, "\(title)")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    }

    /// Presses an arrow key, Home or End as macOS handles it: the menu is asked first.
    func pressInViewMenu(_ key: Int) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: functionKey(key),
            charactersIgnoringModifiers: functionKey(key), isARepeat: false, keyCode: 0))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        #expect(menu.performKeyEquivalent(with: event), "the menu has the key")
    }

    /// The grid and the filmstrip have to agree about the photos both show.
    func expectBothShowTheSelection(_ comment: Comment, _ location: SourceLocation = #_sourceLocation) throws {
        for view in try both {
            let shown = Set(view.indexPathsForVisibleItems().map(\.item))
            #expect(selectedCells(in: view) == selected.filter(shown.contains), comment, sourceLocation: location)
            let activeCells = selected.count > 1 ? [active].compactMap { $0 }.filter(shown.contains) : []
            #expect(selectedCells(in: view, [.active]) == activeCells, comment, sourceLocation: location)
        }
    }
}

/// The character that AppKit has for a key without one.
private func functionKey(_ key: Int) -> String {
    UnicodeScalar(key).map { String(Character($0)) } ?? ""
}

extension WindowTests {
    /// Between two pixels, macOS would move the photos in its next layout.
    @Test(arguments: [NSSize(width: 1_200, height: 800), NSSize(width: 1_201, height: 801)], [1, 2] as [CGFloat])
    func theChosenPhotoIsShownOnWholePixels(size: NSSize, pixelsPerPoint: CGFloat) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: size, pixelsPerPoint: pixelsPerPoint)
        defer { app.close() }
        try await app.showPhotos(200)
        func expectWholePixels(_ comment: Comment) throws {
            for view in try app.both {
                let place = try #require(view.enclosingScrollView).contentView.bounds.origin
                try #require(max(place.x, place.y) > 100, "it has scrolled")
                for part in [place.x * pixelsPerPoint, place.y * pixelsPerPoint] {
                    #expect(part == part.rounded(), comment)
                }
            }
        }
        for number in [60, 107] {
            app.model.selectItem(10_000 + Int64(number))
            await app.settle()
            try expectWholePixels("photo \(number)")
        }
        await app.resize(to: NSSize(width: size.width + 51, height: size.height))
        try expectWholePixels("in a wider window")
    }

    @Test func clickingSelectsAsInLightroom() async throws {
        let app = try await openApp()
        defer { app.close() }
        for view in try app.both {
            try await app.click(1, in: view)
            #expect(app.selected == [1] && app.active == 1)
            try app.expectBothShowTheSelection("a click")
            try await app.click(3, in: view, .command)
            #expect(app.selected == [1, 3] && app.active == 1)
            try app.expectBothShowTheSelection("Command")
            try await app.click(3, in: view)
            #expect(app.selected == [1, 3] && app.active == 3, "another active one")
            try app.expectBothShowTheSelection("another active one")
            try await app.click(3, in: view, .command)
            #expect(app.selected == [1] && app.active == 1, "the active one left")
            try app.expectBothShowTheSelection("the active one left")
            try await app.click(3, in: view)
            #expect(app.selected == [3])

            try await app.click(nil, in: view, .command)
            #expect(app.selected == [3], "Command beside the photos keeps it")
            try await app.click(nil, in: view)
            #expect(app.selected.isEmpty)
            try app.expectBothShowTheSelection("empty space")
        }
    }

    @Test func shiftClickSelectsARange() async throws {
        let app = try await openApp()
        defer { app.close() }
        for view in try app.both {
            try await app.click(3, in: view)
            try await app.click(0, in: view, .shift)
            #expect(app.selected == [0, 1, 2, 3] && app.active == 3)
            try await app.click(2, in: view, .shift)
            #expect(app.selected == [2, 3] && app.active == 3)
            try app.expectBothShowTheSelection("a range")
            try await app.click(nil, in: view)
        }
        // It can begin in one of them and end in the other.
        try await app.click(1, in: try app.grid())
        try await app.click(4, in: try #require(app.filmstrip), .shift)
        #expect(app.selected == [1, 2, 3, 4])
    }

    @Test func theKeyboardSelectsRanges() async throws {
        let app = try await openApp()
        defer { app.close() }
        let grid = try app.grid()
        let columns = grid.indexPathsForVisibleItems().filter {
            grid.layoutAttributesForItem(at: $0)?.frame.minY == grid.layoutAttributesForItem(at: [0, 0])?.frame.minY
        }.count
        try #require(columns > 2)
        try await app.click(1, in: grid)
        try await app.press(.right, .shift)
        try await app.press(.right, .shift)
        #expect(app.selected == [1, 2, 3] && app.active == 1)
        try await app.press(.left, .shift)
        #expect(app.selected == [1, 2])
        try await app.press(.down, .shift)
        #expect(app.selected == Array(1...2 + columns))
        try await app.press(.up, .shift)
        #expect(app.selected == [1, 2])
        for _ in 0..<8 { try await app.press(.down, .shift) }
        #expect(app.selected == Array(1...2 + 8 * columns) && app.active == 1)
        #expect(try app.showsWholeCell(ofItem: 2 + 8 * columns), "the end of the range")
        try app.expectBothShowTheSelection("a range")

        try await app.press(.down)
        #expect(app.selected == [1 + columns])
        #expect(try app.showsWholeCell(ofItem: 1 + columns))
        try await app.press(.escape)
        #expect(app.selected.isEmpty)

        let filmstrip = try #require(app.filmstrip)
        app.model.selectItem(10_002)
        await app.settle()
        try await app.click(1, in: filmstrip)
        try await app.press(.right, .shift)
        #expect(app.selected == [1, 2])
        try await app.press(.down)
        #expect(app.selected == [1, 2], "a single row has nothing below")
        try await app.press(.escape)
        #expect(app.selected.isEmpty)
    }

    @Test func theArrowKeysStopAtTheEnds() async throws {
        let app = try await openApp(photos: 31)
        defer { app.close() }
        let grid = try app.grid()
        try await app.click(0, in: grid)
        try await app.press(.left)
        try await app.press(.up)
        #expect(app.selected == [0])
        // The last of six rows has only one photo.
        try await app.click(2, in: grid)
        for _ in 0..<6 { try await app.press(.down) }
        #expect(app.selected == [30], "there is none right below")
        try await app.press(.right)
        #expect(app.selected == [30])
    }

    @Test func withoutASelectionTheKeyboardStartsWithWhatISee() async throws {
        let app = try await openApp()
        defer { app.close() }
        let grid = try app.grid()
        app.window.makeFirstResponder(grid)
        try app.scrollGrid(to: 2_000)
        await app.settle()
        let first = try app.photosInView().range.lowerBound
        #expect(first > 0)
        try await app.press(.right)
        #expect(app.selected == [first])
    }

    @Test func theEditMenuChangesTheSelection() async throws {
        let app = try await openApp()
        defer { app.close() }
        func choose(_ title: String) async throws {
            let menu = NSHostingMenu(rootView: SelectionMenuItems(model: app.model))
            menu.update()
            let item = try #require(menu.items.first { $0.title == title }, "\(title)")
            try #require(item.isEnabled, "\(title)")
            #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
            await app.settle()
        }
        app.model.selectItem(10_002)
        app.model.extendSelection(to: 10_005)
        try await choose("Deselect Active Photo")
        #expect(app.selected == [2, 3, 4] && app.active == 2)
        try await choose("Select Only Active Photo")
        #expect(app.selected == [2])
        try await choose("Select None")
        #expect(app.selected.isEmpty)
        try await choose("Deselect Active Photo")
        #expect(app.selected.isEmpty)
    }

    @Test func theEditMenuHasOnlyWhatChangesTheSelection() {
        #expect(menuTitles(SelectionMenuItems(model: PreviewFixtures.makeModel()))
            == ["-", "Select None", "Select Only Active Photo", "Deselect Active Photo"])
    }

    /// With the mouse, and with the keys while the photos have the keyboard.
    @Test(arguments: [false, true])
    func theViewMenuGoesToAnotherPhoto(withKeys: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        app.model.extendSelection(to: 10_005)
        await app.settle()
        #expect(app.window.makeFirstResponder(try app.grid()))
        for (title, key, photo) in [
            ("Next Photo", NSRightArrowFunctionKey, 2), ("Last Photo", NSEndFunctionKey, 199),
            ("Previous Photo", NSLeftArrowFunctionKey, 198), ("First Photo", NSHomeFunctionKey, 0),
        ] {
            if withKeys {
                try app.pressInViewMenu(key)
            } else {
                try app.chooseInViewMenu(title)
            }
            await app.settle()
            #expect(app.selected == [photo], "\(title)")
            #expect(try app.showsWholeCell(ofItem: photo), "\(title)")
        }
    }

    /// The menu gets the arrow keys first, but the grid scrolls as if it had got them.
    @Test func theArrowKeysOfTheViewMenuScrollNoFurtherThanTheyHaveTo() async throws {
        var places: [CGFloat] = []
        for usesMenu in [false, true] {
            let app = try await openApp()
            defer { app.close() }
            let grid = try app.grid()
            var last = 0
            while try app.showsWholeCell(ofItem: last + 1) { last += 1 }
            app.model.selectItem(Int64(10_001 + last))
            #expect(app.window.makeFirstResponder(grid))
            await app.settle()
            if usesMenu {
                try app.pressInViewMenu(NSRightArrowFunctionKey)
                await app.settle()
            } else {
                try await app.press(.right)
            }
            #expect(app.selected == [last + 1])
            #expect(try app.showsWholeCell(ofItem: last + 1))
            places.append(try app.cellFrame(ofItem: last + 1).minY)
        }
        #expect(places[0] == places[1])
    }

    /// As the arrow keys of the filmstrip itself do in Loupe view.
    @Test func theArrowKeysOfTheViewMenuStayWithinTheSelectionInLoupeView() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        app.model.toggleItem(10_005)
        app.model.openLoupe()
        await app.settle()
        let active = try #require(app.active)
        let filmstrip: NSCollectionView = try #require(app.filmstrip)
        #expect(app.window.makeFirstResponder(filmstrip))
        for key in [NSRightArrowFunctionKey, NSLeftArrowFunctionKey] {
            try app.pressInViewMenu(key)
            await app.settle()
            #expect(app.selected == [1, 4])
        }
        #expect(active == 1 && app.active == 1)
    }

    /// Loupe view changes all selected photos, so I need a quick way back to one.
    @Test func aClickInTheFilmstripSelectsOnlyThatPhotoInLoupeView() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        app.model.extendSelection(to: 10_005)
        let filmstrip = try #require(app.filmstrip)
        try await app.click(2, in: filmstrip)
        #expect(app.selected == [1, 2, 3, 4] && app.active == 2, "beside the grid, the others stay selected")
        app.model.openLoupe()
        await app.settle()
        try await app.click(3, in: try #require(app.filmstrip))
        #expect(app.selected == [3] && app.active == 3)
        try await app.click(5, in: try #require(app.filmstrip), .command)
        #expect(app.selected == [3, 5] && app.active == 3)
        try await app.click(6, in: try #require(app.filmstrip))
        #expect(app.selected == [6])
    }

    /// The menu takes these keys wherever the keyboard is, and hands them on.
    @Test func theKeysOfTheViewMenuAreAboutThePhotosOnlyThere() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_002)
        await app.settle()
        let list = KeyListener(frame: NSRect(x: 0, y: 30, width: 200, height: 24))
        app.window.contentView?.addSubview(list)
        try #require(app.window.makeFirstResponder(list))
        let keys = [NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSHomeFunctionKey, NSEndFunctionKey]
        for key in keys {
            try app.pressInViewMenu(key)
        }
        await app.settle()
        #expect(list.keys == keys.map(functionKey))
        #expect(app.selected == [1])
    }

    @Test func aKeyOfTheMenuGoesToWhatHasTheKeyboard() async throws {
        let app = try await openApp()
        defer { app.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        let slash = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: "/",
            charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
        var runs = 0
        app.window.makeFirstResponder(field)
        SelectionMenuItems.ifForPhotos(event: slash) { runs += 1 }
        #expect(runs == 0)
        #expect(field.currentEditor()?.string == "/")
        // The folder list, for example, which scrolls or looks for a name.
        let list = KeyListener(frame: NSRect(x: 0, y: 30, width: 200, height: 24))
        app.window.contentView?.addSubview(list)
        #expect(app.window.makeFirstResponder(list))
        SelectionMenuItems.ifForPhotos(event: slash) { runs += 1 }
        #expect(runs == 0)
        #expect(list.keys == ["/"])
        app.window.makeFirstResponder(nil)
        SelectionMenuItems.ifForPhotos(event: slash) { runs += 1 }
        #expect(runs == 1)
        app.window.makeFirstResponder(try app.grid())
        SelectionMenuItems.ifForPhotos(event: slash) { runs += 1 }
        #expect(runs == 2)
    }

    /// macOS still has the key that chose the item as the current event, which looks like the key
    /// of an item. It can belong to the window or to none.
    @Test(arguments: [("\r", 36), ("\u{3}", 76), (" ", 49)] as [(String, UInt16)], [true, false])
    func anItemChosenWithAKeyInTheOpenMenuRuns(key: (characters: String, code: UInt16), belongsToWindow: Bool) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selectItem(10_005)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(field)
        try #require(app.window.makeFirstResponder(field))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: belongsToWindow ? app.window.windowNumber : 0, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code))
        func choose(_ title: String, in menu: NSMenu) throws {
            menu.update()
            let index = menu.indexOfItem(withTitle: title)
            try #require(index >= 0 && menu.items[index].isEnabled, "\(title)")
            NSApplication.shared.setValue(event, forKey: "currentEvent")
            defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
            menu.performActionForItem(at: index)
        }

        try choose("First Photo", in: NSHostingMenu(rootView: GridMenuItems(model: app.model)))
        #expect(app.selected == [0])
        try choose("Select None", in: NSHostingMenu(rootView: SelectionMenuItems(model: app.model)))
        #expect(app.selected.isEmpty)
        try #require(app.model.showsFilmstrip)
        try choose("Hide Filmstrip", in: NSHostingMenu(rootView: GridMenuItems(model: app.model)))
        #expect(!app.model.showsFilmstrip)
        try #require(!app.model.filtering.showsBar)
        try choose("Show Filter Bar", in: NSHostingMenu(rootView: GridMenuItems(model: app.model)))
        #expect(app.model.filtering.showsBar)
        #expect(field.currentEditor()?.string == "", "the key is for the menu, not for the text")
    }

    @Test(arguments: PreferredScrollBars.all)
    func selectingAllDoesNotLoadOrScroll(scrollBars: NSScroller.Style) async throws {
        let app = try await openApp(photos: 10_000, scrollBars: scrollBars)
        defer { app.close() }
        // Only the first ones are loaded.
        let contents = try #require(app.model.folderContents)
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder), snapshot: contents.snapshot,
            loadedItems: LoadedMediaItems(contents.snapshot.itemIDs.prefix(300).compactMap { contents.loadedItems[$0] })
        )
        try app.scrollGrid(to: 1_000)
        await app.settle()
        let grid = try app.grid()
        let inView = try app.photosInView()
        app.window.makeFirstResponder(grid)
        // What Select All in the Edit menu sends to the focused view.
        #expect(try #require(app.window.firstResponder).tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil))
        await app.settle()
        #expect(app.model.selection.count == 10_000)
        #expect(app.active == inView.range.lowerBound, "the first one that I see")
        #expect(try app.photosInView() == inView)
        #expect(try #require(app.model.folderContents).loadedItems.count == 300)
        try app.expectBothShowTheSelection("all")
        // Also what comes into view later.
        try await app.scrollGrid(toEnd: true)
        try app.expectBothShowTheSelection("the end")
        #expect(app.selectedCells(in: grid).last == 9_999)
    }

    @Test func theSelectionSurvivesAnotherOrderAndSize() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.click(2, in: try app.grid())
        try await app.click(5, in: try app.grid(), .shift)
        let before = app.model.selection
        app.model.thumbnailSize = ThumbnailGridMetrics.minimumSide
        await app.waitForChosenSize()
        #expect(app.model.selection == before)
        try app.expectBothShowTheSelection("smaller thumbnails")

        let contents = try #require(app.model.folderContents)
        app.model.showFolderContents(FolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(
                folderID: try #require(contents.folder).id, itemIDs: contents.snapshot.itemIDs.reversed()),
            items: []))
        await app.settle()
        #expect(app.model.selection.itemIDs == before.itemIDs && app.active == 2)
        let shown = app.selectedCells(in: try app.grid())
        #expect(!shown.contains(2), "the cells show it in the new order")
    }

    @Test func theToolbarSaysHowManyAreSelectedAndKeepsStill() async throws {
        for size in [HostedApp.smallest, NSSize(width: 1_440, height: 850)] {
            let app = try await openApp(photos: 1_200, size: size)
            defer { app.close() }
            func texts() throws -> [String] {
                try Array(app.controls(["AXStaticText"], named: { text in
                    let texts = ["accessibilityLabel", "accessibilityValue"].compactMap {
                        text.value(forKey: $0) as? String
                    }
                    return texts.first { !$0.isEmpty } ?? ""
                }).keys)
            }
            try await app.click(0, in: try app.grid())
            #expect(try !texts().contains { $0.hasSuffix(" selected") }, "one needs no number")
            /// Without names, because that of the label menu says what it is for.
            func frames() throws -> [NSRect] {
                try app.controls(HostedApp.buttonRoles.union(["AXSlider"])).values
                    .sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) }
            }
            let before = try frames()
            try await app.click(1, in: try app.grid(), .command)
            #expect(try texts().contains(SelectionText.count(2, of: 1_200)), "\(size)")
            try app.grid().selectAll(nil)
            await app.settle()
            #expect(try texts().contains(SelectionText.count(1_200, of: 1_200)), "\(size)")
            #expect(try frames() == before, "\(size)")
            #expect(try app.buttons().keys.contains("Color label for \(1_200.formatted()) photos and videos"))
        }
    }

    @Test func voiceOverSelectsWithItsOwnCommands() async throws {
        let app = try await openApp()
        defer { app.close() }
        let grid = try app.grid()
        func cell(_ index: Int) throws -> NSView {
            try #require(grid.item(at: IndexPath(item: index, section: 0))).view
        }
        func perform(_ name: String, on index: Int) async throws {
            let actions = try #require(try cell(index).accessibilityCustomActions())
            let action = try #require(actions.first { $0.name == name }, "\(name)")
            #expect(action.handler?() == true)
            await app.settle()
        }
        #expect(try cell(1).accessibilityPerformPress())
        await app.settle()
        #expect(app.selected == [1])
        try await perform("Add to Selection", on: 3)
        #expect(app.selected == [1, 3] && app.active == 1)
        #expect(try cell(1).isAccessibilitySelected() && cell(3).isAccessibilitySelected())
        #expect(try cell(1).accessibilityValue() as? String == "Active")
        #expect(try cell(3).accessibilityValue() as? String == nil)
        #expect(try Set(#require(grid.accessibilitySelectedChildren()) as? [NSView] ?? []).isSuperset(of: [cell(1), cell(3)]))
        try await perform("Remove from Selection", on: 1)
        #expect(app.selected == [3])
    }

    @Test func theContextMenuKeepsTheOtherSelectedPhotos() async throws {
        let app = try await openApp()
        defer { app.close() }
        let coordinator = try #require(try app.grid().dataSource as? ThumbnailGridView.Coordinator)
        try await app.click(1, in: try app.grid())
        try await app.click(3, in: try app.grid(), .command)
        _ = coordinator.makeContextMenu(for: IndexPath(item: 3, section: 0))
        #expect(app.selected == [1, 3] && app.active == 3)
        _ = coordinator.makeContextMenu(for: IndexPath(item: 5, section: 0))
        #expect(app.selected == [1, 3] && app.active == 3)
    }
}

@Test func voiceOverHearsTheCountAndTheActivePhoto() {
    let several = MediaSelection([1, 2, 3], activeID: 2)
    #expect(SelectionText.announcement(MediaSelection(), activeName: nil) == "Nothing selected")
    #expect(SelectionText.announcement(MediaSelection(1), activeName: "beach.jpg") == "beach.jpg selected")
    #expect(SelectionText.announcement(several, activeName: "beach.jpg") == "3 selected, beach.jpg is active")
    #expect(SelectionText.announcement(several, activeName: nil) == "3 selected")
}

private let names = ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg", "f.jpg"]

@MainActor
@Test(arguments: Refresh.rescans)
private func severalPhotosStaySelectedAfterARefresh(_ refresh: Refresh) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let active = try await folder.scrollAndSelect("e.jpg")
    let other = try #require(folder.item(named: "b.jpg"))
    folder.model.toggleItem(other.id)
    folder.fileSystem.setListing((["0.jpg"] + names).map { LargeFolder.file($0) }, at: LargeFolder.photosPath)
    try await folder.refresh(refresh)
    #expect(folder.model.folderContents?.snapshot.count == 7)
    #expect(folder.model.selection == MediaSelection([other.id, active.id], activeID: active.id))
}

@MainActor
@Test func severalPhotosStaySelectedInEverySortOrder() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[1])
    model.extendSelection(to: ids[3])
    let selected = model.selection.itemIDs
    for order in [FolderSortOrder.random, .dateAdded, .filename] {
        await model.setFolderSortOrder(order)
        #expect(model.folderSortOrder == order)
        #expect(model.selection.itemIDs == selected && model.selectedItemID == ids[1])
    }
    await model.setFolderSortOrder(.random)
    await model.reshuffleCurrentFolder()
    #expect(model.selection.itemIDs == selected && model.selectedItemID == ids[1])
}

/// In another order, other photos are between the ends of the range.
@MainActor
@Test(arguments: [FolderSortOrder.random, .filename])
func aRangeBeginsAnewInAnotherOrder(order: FolderSortOrder) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    await model.setFolderSortOrder(order == .random ? .filename : .random)
    let before = try #require(model.folderContents?.snapshot.itemIDs)
    // Two photos beside each other that aren't at an end of the other order.
    let start = before[2]
    model.selectItem(start)
    model.extendSelection(to: before[3])
    await model.setFolderSortOrder(order)
    let after = try #require(model.folderContents?.snapshot.itemIDs)
    let from = try #require(after.firstIndex(of: start))
    let end = try #require(after.firstIndex(of: before[3]))
    // Away from the old end, or else not as far.
    let beside = end > from ? from - 1 : from + 1
    model.extendSelection(to: after.indices.contains(beside) ? after[beside] : start)
    #expect(model.selection.itemIDs.isSuperset(of: [start, before[3]]))
}

@MainActor
@Test func theNextActivePhotoLoadsItsDetails() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.toggleItem(ids[5])
    #expect(folder.item(ids[5]) == nil)
    model.toggleItem(ids[0])
    #expect(model.selectedItemID == ids[5])
    await waitUntil { model.selectedItem != nil }
    #expect(model.selectedItem?.displayName == "f.jpg")
}

/// What I change then is for the photo as the check found it.
@MainActor
@Test(arguments: [false, true])
func aRecognizedPhotoTakesThePlaceOfASelectedOne(isOnlyOne: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    // As in `selectionFollowsARenamedPhotoToItsOldItem`: z.jpg is e.jpg, renamed.
    try await folder.refresh(.scheduled)
    let remaining = ["b.jpg", "c.jpg", "d.jpg", "f.jpg"]
    folder.fileSystem.setListing((remaining + ["z.jpg"]).map { LargeFolder.file($0) }, at: LargeFolder.photosPath)
    try await folder.refresh(.folderOpen)
    try await folder.scrollThroughFolder(expectingThumbnailsOf: remaining + ["z.jpg"])
    let renamed = try #require(folder.item(named: "e.jpg"))
    let new = try #require(folder.item(named: "z.jpg"))
    let active = try #require(folder.item(named: "c.jpg"))
    folder.model.selectItem(isOnlyOne ? new.id : active.id)
    if !isOnlyOne { folder.model.toggleItem(new.id) }

    try await folder.refresh(.scheduled)
    #expect(folder.model.folderContents?.snapshot.itemIDs.contains(new.id) == false)
    guard !isOnlyOne else {
        #expect(folder.model.selection == MediaSelection(renamed.id))
        await folder.model.setSelectedItemLabel(.red)
        #expect(try folder.environment.catalogStore.mediaItems(ids: [renamed.id]).first?.colorLabel == .red)
        return
    }
    #expect(folder.model.selection == MediaSelection([active.id, renamed.id], activeID: active.id))
}

/// In random order and with the photos of subfolders, the window first shows the order from before
/// again, which still has the photo that is gone.
@MainActor
@Test(arguments: [FolderSortOrder.random, .filename], [false, true])
func aRecognizedPhotoTakesThePlaceOfTheSelectedOneInAnyOrder(order: FolderSortOrder, isFiltered: Bool) async throws {
    let browser = try await ShuffledBrowser(order: order, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    if isFiltered { await model.filter(labels: [nil]) }
    let shown = browser.shown
    model.selectItem(shown[4])
    try browser.move(shown[4], to: browser.other)
    try browser.report(shown[9], for: shown[4])
    await model.refreshLibrary()
    await model.waitForFilter()
    #expect(!browser.shown.contains(shown[4]))
    #expect(model.selection == MediaSelection(shown[9]))
    #expect(model.replacedItems.isEmpty)
}

/// I asked for photos without a label right before. The search for them doesn't find the photo in its
/// old place anymore, although the window still has it.
@MainActor
@Test func aRecognizedPhotoIsSelectedAlsoIfTheFilterWasFaster() async throws {
    let browser = try await ShuffledBrowser(order: .random)
    defer { browser.remove() }
    let model = browser.model
    let shown = browser.shown
    model.selectItem(shown[4])
    browser.catalog.hold(refreshes: true)
    try browser.move(shown[4], to: browser.other)
    try browser.report(shown[9], for: shown[4])
    let refresh = Task { await model.refreshLibrary() }
    await waitUntil { browser.catalog.isHolding }
    await model.filter(labels: [nil])
    #expect(model.selection == MediaSelection(shown[9]))
    browser.catalog.release()
    await refresh.value
    await model.waitForFilter()
    #expect(model.selection == MediaSelection(shown[9]) && browser.shown == shown.filter { $0 != shown[4] })
}

@MainActor
@Test func aSelectedPhotoThatIsGoneLeavesTheOthersSelected() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let contents = try #require(model.folderContents)
    let ids = contents.snapshot.itemIDs
    model.selectItem(ids[2])
    model.toggleItem(ids[0])
    model.toggleItem(ids[4])
    model.showFolderContents(FolderContents(
        folder: try #require(contents.folder),
        snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: ids.filter { $0 != ids[2] }),
        items: []))
    #expect(model.selection == MediaSelection([ids[0], ids[4]], activeID: ids[4]))
    // Nothing shows the new active one, but the details and the label need it.
    await waitUntil { model.selectedItem != nil }
    #expect(model.selectedItem?.displayName == "e.jpg")
}

/// As after ⌘A and hiding the photos of subfolders: nearly all photos leave the view, and
/// only some of them were loaded.
@MainActor
@Test func onlyLoadedPhotosAreForgottenWhenTheSelectionShrinks() async throws {
    let folder = try await LargeFolder(names: (0..<12).map { String(format: "%02d.jpg", $0) })
    defer { folder.remove() }
    let model = folder.model
    let contents = try #require(model.folderContents)
    let ids = contents.snapshot.itemIDs
    let (staying, loaded, unloaded) = (Array(ids[..<3]), Array(ids[..<8]), ids[8...])
    model.loadItemsIfNeeded(ids: loaded)
    await waitUntil { folder.items.count == loaded.count }
    for item in folder.items { model.requestThumbnail(for: item) }
    await waitUntil { folder.showsDetailsAndThumbnails(of: loaded) }
    // A photo that isn't loaded never has this. Here it counts the photos that the main
    // thread doesn't go through.
    for id in unloaded { model.thumbnails[id] = .loading }

    model.selectAllItems(activating: nil)
    model.showFolderContents(FolderContents(
        folder: try #require(contents.folder),
        snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: staying),
        items: []))
    #expect(model.selection.itemIDs == Set(staying))
    #expect(contents.loadedItems.count == staying.count)
    #expect(folder.showsDetailsAndThumbnails(of: staying))
    #expect(Set(model.thumbnails.states.keys) == Set(staying).union(unloaded))
}
#endif

/// A view with the keyboard that isn't the photos.
private final class KeyListener: NSView {
    private(set) var keys: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { keys.append(event.characters ?? "") }
}
