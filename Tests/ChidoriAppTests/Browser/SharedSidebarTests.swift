// Scenarios: features/browsing/shared-sidebar.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A folder with this many others in it. The first ones have two folders each, so that opening them
/// makes the tree higher.
private func folderList(rows count: Int) throws -> FolderList {
    func row(_ id: Int, _ parent: Int64?, _ path: String, depth: Int) throws -> LibraryFolderRow {
        LibraryFolderRow(folder: try Folder(
            id: Int64(id), volumeID: 1, parentID: parent, path: RelativePath(path), indexState: .notIndexed), depth: depth)
    }
    var rows = [try row(1, nil, "Library", depth: 0)]
    for number in 1..<count {
        let name = "Library/\(10_000 + number)"
        rows.append(try row(1 + number, 1, name, depth: 1))
        if number <= 3 {
            rows.append(try row(100_000 + number, Int64(1 + number), "\(name)/A", depth: 2))
            rows.append(try row(200_000 + number, Int64(1 + number), "\(name)/B", depth: 2))
        }
    }
    return FolderList(rows: rows)
}

@MainActor
private func openApp(
    folders count: Int, collections: Int, size: NSSize = HostedApp.smallest, scrollBars: NSScroller.Style? = nil,
    defaults: UserDefaults? = nil
) async throws -> HostedApp {
    let model = try PreviewFixtures.makeModel(using: PreviewFixtures.makeEnvironment(), loupeDefaults: defaults)
    for number in 0..<collections { try model.addCollection("Trip \(1_001 + number)") }
    model.folderList = try folderList(rows: count)
    let app = await HostedApp(model, size: size, scrollBars: scrollBars)
    await waitUntil { model.collections.isShown }
    await app.settle()
    try #require(app.folderTree().numberOfRows == count)
    return app
}

@MainActor
private extension HostedApp {
    func collections() throws -> NSOutlineView {
        try #require(views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
    }

    /// Where a list is in the window. The folders go on under the toolbar and their heading.
    func frame(_ list: NSOutlineView) throws -> NSRect {
        let view = try #require(list.enclosingScrollView)
        return view.convert(view.bounds, to: nil)
    }

    func frame(ofRow row: Int, in list: NSOutlineView) -> NSRect { list.convert(list.rect(ofRow: row), to: nil) }

    func heading(_ name: String) throws -> NSRect {
        let heading = try #require(try element("AXHeading", hasPrefix: name), "\(name)")
        return window.convertFromScreen(try #require(heading.value(forKey: "accessibilityFrame") as? NSRect))
    }

    var edge: PaneEdgeView? {
        views(PaneEdgeView.self).first { $0.accessibilityLabel() == "Collections size" }
    }

    /// The height of the line between the lists above the window's lower edge.
    func line() throws -> CGFloat {
        let edge = try #require(edge)
        return edge.convert(edge.bounds, to: nil).minY + 5
    }

    /// The height of the sidebar below the window's toolbar.
    var sidebarHeight: CGFloat { window.contentLayoutRect.height }

    func mouse(_ type: NSEvent.EventType, y: CGFloat, clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 100, y: y), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    /// The view that gets a click there.
    func view(atHeight y: CGFloat) throws -> NSView? {
        let content = try #require(window.contentView)
        let point = NSPoint(x: 100, y: y)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }

    func dragLine(by distances: CGFloat..., check: () throws -> Void = {}) async throws {
        let start = try line()
        let view = try #require(try view(atHeight: start) as? PaneEdgeView)
        view.mouseDown(with: try mouse(.leftMouseDown, y: start))
        for distance in distances {
            view.mouseDragged(with: try mouse(.leftMouseDragged, y: start + distance))
            await settle()
            try check()
        }
        view.mouseUp(with: try mouse(.leftMouseUp, y: start + (distances.last ?? 0)))
        await settle()
    }

    func doubleClickLine() async throws {
        let view = try #require(try view(atHeight: line()) as? PaneEdgeView)
        for clicks in 1...2 {
            view.mouseDown(with: try mouse(.leftMouseDown, y: line(), clicks: clicks))
            view.mouseUp(with: try mouse(.leftMouseUp, y: line(), clicks: clicks))
        }
        await settle()
    }

    func isEnabled(_ title: String) throws -> Bool {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.title == title }, "\(title)").isEnabled
    }

    func chooseInMenu(_ title: String) async throws {
        try #require(try isEnabled(title), "\(title)")
        chooseItem(title, in: GridMenuItems(model: model))
        await settle()
    }

    /// The first row that the toolbar doesn't cover, and where it is.
    func firstRowInView(of list: NSOutlineView) throws -> NSRect {
        let area = try frame(list)
        let row = list.row(at: list.convert(NSPoint(x: area.midX, y: sidebarHeight - 1), from: nil))
        try #require(row >= 0)
        return frame(ofRow: row, in: list)
    }

    /// Scrolls to this distance from the first row, or as far as the list goes.
    func scroll(_ list: NSOutlineView, to y: CGFloat) async throws {
        let area = try #require(list.enclosingScrollView)
        let clip = area.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        area.reflectScrolledClipView(clip)
        await settle()
    }

    /// Where the rows are that are whole in view, below the toolbar.
    func framesInView(of list: NSOutlineView) throws -> [Int: NSRect] {
        var area = try frame(list)
        area.size.height = min(area.maxY, sidebarHeight) - area.minY
        let frames = (0..<list.numberOfRows).map { ($0, frame(ofRow: $0, in: list)) }
        return Dictionary(uniqueKeysWithValues: frames.filter { area.contains($0.1) })
    }

    /// Presses the button of the heading, as a click on it does.
    func pressHeading(_ name: String) async throws {
        let button = try #require(try element("AXButton", name), "\(name)")
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await settle()
    }
}

private let toCollections = "More Room for Collections"
private let toFolders = "More Room for Folders"
private let automatic = "Share Sidebar Automatically"

/// The line, a heading, three rows and the space below them.
private let smallest: CGFloat = 1 + 26 + 3 * 24 + 10

extension WindowTests {
    // MARK: - Sharing

    @Test(arguments: [HostedApp.smallest, NSSize(width: 960, height: 800)])
    func manyCollectionsUseWhatFewFoldersLeave(size: NSSize) async throws {
        let app = try await openApp(folders: 13, collections: 170, size: size)
        defer { app.close() }
        // The heading, the rows and the space below them.
        let needed: CGFloat = 26 + 13 * 24 + 10
        #expect(try app.line() == max(app.sidebarHeight - needed, (app.sidebarHeight * 0.4).rounded(.down)))
        let last = try app.frame(ofRow: 12, in: app.folderTree())
        if size.height == 800 {
            #expect(last.minY - (try app.line()) == 10, "all folders are in view, with some space below")
        }
    }

    @Test func manyFoldersUseWhatFewCollectionsLeave() async throws {
        let app = try await openApp(folders: 5_000, collections: 1)
        defer { app.close() }
        #expect(try app.line() == smallest, "a single collection still has room for three")
        #expect(try app.frame(app.folderTree()).minY == smallest)
    }

    /// All of them fit, and nothing is left empty below them.
    @Test func theCollectionsTakeNoMoreThanTheyNeed() async throws {
        let app = try await openApp(folders: 5_000, collections: 5)
        defer { app.close() }
        #expect(try app.line() == 27 + 5 * 24 + 10)
        #expect(try app.frame(ofRow: 4, in: app.collections()).minY == 10, "some space below the last row")
    }

    @Test func whereBothNeedMoreTheFoldersGet60Percent() async throws {
        let app = try await openApp(folders: 5_000, collections: 170)
        defer { app.close() }
        #expect(abs(try app.line() - app.sidebarHeight * 0.4) <= 1)
        let list = try app.collections()
        // At its end, some space is below the last row too.
        list.scrollToEndOfDocument(nil)
        await app.settle()
        #expect(try app.frame(ofRow: 169, in: app.collections()).minY == 10)
        #expect(app.window.contentLayoutRect.height == 500)
    }

    @Test func withoutCollectionsTheFoldersHaveTheRest() async throws {
        let app = try await openApp(folders: 13, collections: 0)
        defer { app.close() }
        #expect(try app.line() == smallest)
        #expect(app.names().contains("No collections yet."))
    }

    // MARK: - The headings

    @Test func bothListsHaveTheSameHeadingAndInsets() async throws {
        for scrollBars in [NSScroller.Style.overlay, .legacy] {
            let app = try await openApp(
                folders: 5, collections: 3, size: NSSize(width: 960, height: 600), scrollBars: scrollBars)
            defer { app.close() }
            let (folders, collections) = (try app.heading("Folders"), try app.heading("Collections"))
            #expect(folders.minX == collections.minX)
            #expect(folders.height == collections.height)
            // The heading is right below the toolbar, and the first row right below the heading.
            let first = try app.frame(ofRow: 0, in: app.folderTree())
            #expect(first.maxY == app.sidebarHeight - 26)
            #expect(folders.maxY <= app.sidebarHeight && folders.minY >= first.maxY)
            // Neither has a scroll bar at its lower edge, because no row is too wide.
            for list in try [app.folderTree(), app.collections()] {
                let area = try #require(list.enclosingScrollView)
                #expect(area.contentSize.height == area.frame.height, "\(scrollBars.rawValue)")
            }
            // Also after their rows have changed.
            for step in ["at first", "with another folder", "with another collection"] {
                let rows = try [app.folderTree(), app.collections()].map { app.frame(ofRow: 0, in: $0) }
                #expect(
                    rows[0].width == rows[1].width && rows[0].minX == rows[1].minX && rows[0].width == 260,
                    "\(step), \(scrollBars.rawValue): \(rows)")
                if step == "at first" {
                    app.model.folderList = try folderList(rows: 6)
                } else {
                    try app.model.addCollection(step)
                    await app.model.readCollections()
                }
                await app.settle()
            }
            // Only the collections can be hidden.
            #expect(try app.element("AXButton", "Hide Collections") != nil)
            #expect(try app.element("AXButton", "Hide Folders") == nil)
        }
    }

    @Test func theFoldersStillScrollUnderTheToolbar() async throws {
        let app = try await openApp(folders: 5_000, collections: 3)
        defer { app.close() }
        let tree = try app.folderTree()
        #expect(try app.frame(tree).maxY == app.window.frame.height)
        // A row that comes into view at the top isn't under the toolbar.
        tree.scrollRowToVisible(4_000)
        tree.scrollRowToVisible(2_000)
        await app.settle()
        let row = app.frame(ofRow: 2_000, in: tree)
        #expect(row.maxY <= app.sidebarHeight && row.maxY > app.sidebarHeight - 50)
        // The heading went away with the first row, and comes back with it.
        #expect(try app.heading("Folders").minY > app.window.frame.height)
        try await tryTheStart(app) { tree.scrollRowToVisible(0) }
    }

    @Test(.enabled(if: PretendWindow.wheelScrolls, "The display is asleep"))
    func theWheelBringsTheHeadingBack() async throws {
        let app = try await openApp(folders: 5_000, collections: 170)
        defer { app.close() }
        try await tryTheStart(app) {
            try #require(try app.folderTree().enclosingScrollView).scrollWheel(with: app.wheelUp())
        }
    }

    /// At the start, the first row is below the toolbar and the heading.
    private func tryTheStart(_ app: HostedApp, goingBack: () throws -> Void) async throws {
        let tree = try app.folderTree()
        tree.scrollRowToVisible(40)
        await app.settle()
        try #require(app.frame(ofRow: 0, in: tree).maxY > app.sidebarHeight)
        try goingBack()
        await waitUntil { app.frame(ofRow: 0, in: tree).maxY == app.sidebarHeight - 26 }
    }

    // MARK: - Rows stay

    @Test func openingAFolderMovesOnlyTheLine() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let tree = try app.folderTree()
        let before = try app.line()
        let row = app.frame(ofRow: 1, in: tree)
        tree.expandItem(tree.item(atRow: 1))
        await app.settle()
        #expect(try app.line() == before - 48, "the two folders in it")
        #expect(app.frame(ofRow: 1, in: tree) == row)
        tree.collapseItem(tree.item(atRow: 1))
        await app.settle()
        #expect(try app.line() == before)
        #expect(app.frame(ofRow: 1, in: tree) == row)
    }

    /// The line covers some of them, or shows more. AppKit would move all of them with it.
    @Test(arguments: [0, 1_200, 10_000])
    func theCollectionsStayOnTheScreenWhenAFolderOpens(start: CGFloat) async throws {
        let app = try await openApp(folders: 5, collections: 170, size: NSSize(width: 960, height: 800))
        defer { app.close() }
        let (tree, list) = (try app.folderTree(), try app.collections())
        try await app.scroll(list, to: start)
        let before = try app.framesInView(of: list)
        try #require(before.count > 20)
        if start == 10_000 { #expect(before[169]?.minY == 10, "nothing scrolls further") }
        tree.expandItem(tree.item(atRow: 1))
        await app.settle()
        let after = try app.framesInView(of: list)
        #expect(after.count == before.count - 2, "the line covers two of them")
        for (row, frame) in after { #expect(before[row] == frame, "\(row)") }
        #expect(after.keys.max() == before.keys.max())
        tree.collapseItem(tree.item(atRow: 1))
        await app.settle()
        #expect(try app.framesInView(of: list) == before)
    }

    /// Nothing is above the first row that could come into view instead.
    @Test func atTheStartTheCollectionsMoveNoFurtherThanNeeded() async throws {
        let app = try await openApp(folders: 7, collections: 170)
        defer { app.close() }
        let (tree, list) = (try app.folderTree(), try app.collections())
        tree.expandItem(tree.item(atRow: 1))
        await app.settle()
        try await app.scroll(list, to: 14)
        let before = app.frame(ofRow: 5, in: list)
        tree.collapseItem(tree.item(atRow: 1))
        await app.settle()
        #expect(app.frame(ofRow: 5, in: list) == before.offsetBy(dx: 0, dy: 48 - 14))
        #expect(try app.frame(ofRow: 0, in: list).maxY == app.line() - 27)
    }

    /// They move with what stays in view, but no further. The open one can be another one than the
    /// highlighted one. One that is cut off stays in view just as far.
    @Test(arguments: [
        (highlighted: 1, open: Int?.none, start: 0, first: 1), (40, 1, 0, 1), (1, 40, 0, 1), (0, 2, 0, 0), (0, nil, 14, 0),
    ])
    func theHighlightedAndTheOpenCollectionStayInView(
        highlighted: Int, open: Int?, start: CGFloat, first: Int
    ) async throws {
        let app = try await openApp(folders: 5, collections: 170, size: NSSize(width: 960, height: 800))
        defer { app.close() }
        let (tree, list) = (try app.folderTree(), try app.collections())
        let rows = app.model.collections.nodes.map(\.id)
        app.model.collections.highlighted = rows[highlighted]
        if let open, case .collection(let id) = rows[open] { app.model.collections.requested = id }
        await app.settle()
        try await app.scroll(list, to: start)
        tree.expandItem(tree.item(atRow: 1))
        await app.settle()
        #expect(try app.frame(ofRow: first, in: list).maxY == app.line() - 27 + start)
    }

    /// The same for the folders, whose lower edge moves.
    @Test(arguments: [[Int](), [12], [0, 12]])
    func theFoldersStayWhenACollectionFolderOpens(selected: [Int]) async throws {
        let app = try await openApp(folders: 13, collections: 4)
        defer { app.close() }
        let folder = try app.model.addCollectionFolder("A")
        for number in 1...3 { try app.model.addCollection("In A \(number)", in: folder) }
        await app.model.readCollections()
        app.model.selectedFolderIDs = selected.map { app.model.folderList.rows.filter { $0.depth < 2 }[$0].folder.id }
        await app.settle()
        let (tree, list) = (try app.folderTree(), try app.collections())
        try #require(tree.selectedRowIndexes == IndexSet(selected))
        try await app.scroll(tree, to: -78)
        let before = app.frame(ofRow: 3, in: tree)
        let line = try app.line()
        list.expandItem(list.item(atRow: 0))
        await app.settle()
        try #require(try app.line() > line)
        if selected == [12] {
            #expect(try app.frame(ofRow: 12, in: tree).minY == app.line())
        } else {
            // There is no room for the last one with the first one. The rows get wider where a
            // scroll bar that is always visible goes away.
            #expect(app.frame(ofRow: 3, in: tree).minY == before.minY)
        }
    }

    /// The whole list is lower or higher on the screen then.
    @Test func theCollectionsMoveWithTheWindow() async throws {
        let size = NSSize(width: 960, height: 700)
        let app = try await openApp(folders: 5, collections: 170, size: size)
        defer { app.close() }
        let list = try app.collections()
        func distance() throws -> CGFloat { try app.line() - app.frame(ofRow: 30, in: list).maxY }
        for isChosen in [false, true] {
            if isChosen { try await app.dragLine(by: -100) }
            try await app.scroll(list, to: 600)
            let before = try distance()
            for height in [900.0, 600, 700] {
                await app.resize(to: NSSize(width: 960, height: height))
                #expect(try distance() == before, "\(isChosen), \(height)")
            }
        }
        // It knows its new place, also if it kept its height.
        await app.resize(to: NSSize(width: 960, height: 900))
        let before = app.frame(ofRow: 30, in: list)
        try await app.dragLine(by: 30)
        #expect(app.frame(ofRow: 30, in: list) == before)
    }

    /// What the line covered comes back with it.
    @Test func draggingTheLineLeavesTheRowsWhereTheyAre() async throws {
        let app = try await openApp(folders: 30, collections: 170, size: NSSize(width: 960, height: 800))
        defer { app.close() }
        let (tree, list) = (try app.folderTree(), try app.collections())
        let before = (app.frame(ofRow: 9, in: tree), app.frame(ofRow: 9, in: list))
        try await app.dragLine(by: -20, -130, -50) {
            #expect(app.frame(ofRow: 9, in: tree) == before.0)
            #expect(app.frame(ofRow: 9, in: list) == before.1)
        }
        try await app.dragLine(by: 50)
        #expect(app.frame(ofRow: 9, in: list) == before.1)
        #expect(try app.frame(ofRow: 0, in: list).maxY == app.line() - 27)
    }

    @Test func theCollectionsStayWhileThePointerIsOverThem() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let list = try app.collections()
        let row = app.frame(ofRow: 3, in: list)
        try app.movePointer(overCollections: true)
        await app.settle()
        // Indexing finds folders, and counts change.
        app.model.folderList = try folderList(rows: 9)
        app.model.photoCounts = [1: 12_345]
        await app.settle()
        try #require(app.folderTree().numberOfRows == 9)
        #expect(app.frame(ofRow: 3, in: list) == row)
        let line = try app.line()
        let folder = try app.frame(ofRow: 1, in: app.folderTree())
        try app.movePointer(overCollections: false)
        await app.settle()
        #expect(try app.line() == line - 4 * 24)
        let after = try app.frame(ofRow: 1, in: app.folderTree())
        // The width changes with a scroll bar that is always visible.
        #expect(after.minY == folder.minY, "\(after) \(folder)")
    }

    /// The line can be dragged from a little above it. If it went away before the press, that would open
    /// a folder.
    @Test func theLineStaysWhileThePointerIsOnIt() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let line = try app.line()
        for (distance, stays) in [(3.5, false), (2.5, true), (-2, true)] {
            try app.movePointer(to: line + distance)
            app.model.folderList = try folderList(rows: 9)
            await app.settle()
            #expect(try app.line() == (stays ? line : line - 4 * 24), "\(distance)")
            #expect(try app.view(atHeight: line + distance) is PaneEdgeView == stays)
            try app.movePointer(overCollections: false)
            app.model.folderList = try folderList(rows: 5)
            await app.settle()
            try #require(try app.line() == line)
        }
    }

    /// The pointer leaves the list for that, but the user goes on there. macOS may not say afterwards
    /// where the pointer is.
    @Test(arguments: ["a menu", "a sheet", "a collection being dragged", "the line being dragged"], [false, true])
    func theLineStaysWhileTheUserIsBusyWithACollection(busyWith: String, comesBack: Bool) async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let list = try app.collections()
        let line = try app.line()
        let center = NotificationCenter.default
        let sheet = PretendWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let edge = try #require(app.edge)
        let source = try #require(list.dataSource)
        try app.movePointer(to: line - 50)
        switch busyWith {
        case "a menu":
            center.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        case "a sheet":
            app.window.openForSheets()
            app.window.beginSheet(sheet, completionHandler: nil)
            // A menu in the sheet, once the pointer is there.
            app.window.pointer = NSPoint(x: 500, y: 300)
            center.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
            center.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        case "a collection being dragged":
            source.outlineView?(
                list, draggingSession: NSDraggingSession(), willBeginAt: .zero, forItems: [try #require(list.item(atRow: 0))])
        default:
            edge.mouseDown(with: try app.mouse(.leftMouseDown, y: line))
        }
        await app.settle()
        try app.movePointer(overCollections: false)
        app.model.folderList = try folderList(rows: 9)
        await app.settle()
        #expect(try app.line() == line)

        // It ends without a word about the pointer.
        app.window.pointer = NSPoint(x: comesBack ? 100 : 500, y: line - 50)
        switch busyWith {
        case "a menu":
            center.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        case "a sheet":
            app.window.endSheet(sheet)
            await waitUntil { app.window.attachedSheet == nil }
        case "a collection being dragged":
            source.outlineView?(list, draggingSession: NSDraggingSession(), endedAt: .zero, operation: [])
        default:
            edge.mouseUp(with: try app.mouse(.leftMouseUp, y: line))
        }
        await app.settle()
        #expect(try app.line() == (comesBack ? line : line - 4 * 24))
        try app.movePointer(overCollections: false)
        await app.settle()
        #expect(try app.line() == line - 4 * 24)
    }

    /// macOS may not say either that the pointer came to the collections meanwhile. It rests there, so
    /// nothing says so later.
    @Test(arguments: ["a menu", "a sheet"], [true, false])
    func theLineStaysForAPointerThatCameWhileTheUserWasBusy(busyWith: String, comes: Bool) async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let line = try app.line()
        let center = NotificationCenter.default
        let sheet = PretendWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        // Over the folders.
        try app.movePointer(to: line + 60)
        if busyWith == "a menu" {
            center.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        } else {
            app.window.openForSheets()
            app.window.beginSheet(sheet, completionHandler: nil)
        }
        app.window.pointer = NSPoint(x: 100, y: comes ? line - 50 : line + 60)
        await app.settle()
        #expect(app.model.sidebar.held == nil)
        if busyWith == "a menu" {
            center.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        } else {
            app.window.endSheet(sheet)
            await waitUntil { app.window.attachedSheet == nil }
        }
        await app.settle()
        app.model.folderList = try folderList(rows: 9)
        await app.settle()
        #expect(try app.line() == (comes ? line : line - 4 * 24))
        try app.movePointer(overCollections: false)
        await app.settle()
        #expect(try app.line() == line - 4 * 24)
    }

    /// The pointer is where the collections were, and a menu closes there.
    @Test func aHiddenListHoldsNoLine() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let start = try app.gridFrame().minX
        try await app.toggleSidebar(photosStartAt: 0)
        app.window.pointer = NSPoint(x: 100, y: 50)
        let center = NotificationCenter.default
        center.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        center.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        #expect(app.model.sidebar.held == nil)
        app.window.pointer = nil
        try await app.toggleSidebar(photosStartAt: start)
        let line = try app.line()
        app.model.folderList = try folderList(rows: 9)
        await app.settle()
        #expect(try app.line() == line - 4 * 24)
    }

    /// AppKit then says nothing about the end of the drag.
    @Test func hidingTheListEndsADragInIt() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let list = try app.collections()
        list.dataSource?.outlineView?(
            list, draggingSession: NSDraggingSession(), willBeginAt: .zero, forItems: [try #require(list.item(atRow: 0))])
        #expect(app.model.sidebar.isDragging)
        app.model.sidebar.showsCollections = false
        await app.settle()
        #expect(!app.model.sidebar.isDragging)
    }

    /// AppKit doesn't say then that the pointer left.
    @Test(arguments: ["the sidebar", "the list", "the window"])
    func hidingWhatIsUnderThePointerLetsTheLineMoveAgain(hidden: String) async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let line = try app.line()
        try app.movePointer(overCollections: true)
        switch hidden {
        case "the sidebar":
            let start = try app.gridFrame().minX
            try await app.toggleSidebar(photosStartAt: 0)
            try await app.toggleSidebar(photosStartAt: start)
        case "the list":
            try await app.pressHeading("Hide Collections")
            try await app.pressHeading("Show Collections")
        default:
            app.closeForGood()
            await app.reopen()
        }
        app.model.folderList = try folderList(rows: 9)
        await app.settle()
        #expect(try app.line() == line - 4 * 24)
    }

    /// macOS puts the scroll bar where the list is between its start and its end, and lets a trackpad's
    /// scrolling end there. Both would leave out the heading.
    @Test func theHeadingBelongsToWhatScrolls() async throws {
        let app = try await openApp(folders: 5_000, collections: 3)
        defer { app.close() }
        let tree = try app.folderTree()
        let bar = try #require(tree.enclosingScrollView?.verticalScroller)
        #expect(bar.doubleValue == 0)
        try await app.scroll(tree, to: -52)
        try #require(try app.frame(ofRow: 0, in: tree).maxY == app.sidebarHeight)
        #expect(bar.doubleValue > 0, "the heading is above the first row in view")
    }

    /// The list then has more or fewer rows itself, and nothing else tells the sidebar.
    @Test func closingACollectionFolderMovesTheLineOnceThePointerIsGone() async throws {
        let app = try await openApp(folders: 13, collections: 4, size: NSSize(width: 960, height: 700))
        defer { app.close() }
        let folder = try app.model.addCollectionFolder("A")
        for number in 1...3 { try app.model.addCollection("In A \(number)", in: folder) }
        await app.model.readCollections()
        await app.settle()
        let list = try app.collections()
        try #require(list.numberOfRows == 5)
        #expect(try app.line() == 27 + 5 * 24 + 10)
        list.expandItem(list.item(atRow: 0))
        await app.settle()
        try #require(list.numberOfRows == 8)
        #expect(try app.line() == 27 + 8 * 24 + 10)
        let row = app.frame(ofRow: 0, in: list)
        try app.movePointer(overCollections: true)
        list.collapseItem(list.item(atRow: 0))
        await app.settle()
        #expect(app.frame(ofRow: 0, in: list) == row)
        try app.movePointer(overCollections: false)
        await app.settle()
        #expect(try app.line() == 27 + 5 * 24 + 10)
    }

    /// At its end, the folders' list moves with the line. That must not happen just when the pointer
    /// gets there.
    @Test func theFoldersStayWhenThePointerComesFromTheCollections() async throws {
        let app = try await openApp(folders: 5_000, collections: 1)
        defer { app.close() }
        let folder = try app.model.addCollectionFolder("A")
        for number in 1...10 { try app.model.addCollection("In A \(number)", in: folder) }
        await app.model.readCollections()
        await app.settle()
        let list = try app.collections()
        list.expandItem(list.item(atRow: 0))
        await app.settle()
        let tree = try app.folderTree()
        try await app.scroll(tree, to: 1_000_000)
        let line = try app.line()
        try app.movePointer(overCollections: true)
        list.collapseItem(list.item(atRow: 0))
        await app.settle()
        let rows = try app.framesInView(of: tree)
        try app.movePointer(to: line + 30)
        await app.settle()
        #expect(try app.framesInView(of: tree) == rows)
        #expect(try app.line() == line)
        try app.movePointer(overCollections: false)
        await app.settle()
        #expect(try app.line() < line)
    }

    /// Also at the start of the list, where nothing has to be scrolled otherwise.
    @Test(arguments: [CGFloat(-1_000), 2_400])
    func foldersFoundAboveThePointerDoNotMoveTheRowUnderIt(start: CGFloat) async throws {
        let app = try await openApp(folders: 5_000, collections: 1)
        defer { app.close() }
        let tree = try app.folderTree()
        let all = app.model.folderList
        // Two rows below the first one in view, and three above the pointer.
        let first = start < 0 ? 1 : 98
        app.model.folderList = all.without(first + 5)
        try await app.scroll(tree, to: start)
        let y = app.sidebarHeight - 200
        let row = tree.row(at: tree.convert(NSPoint(x: 100, y: y), from: nil))
        let item = tree.item(atRow: row)
        let before = app.frame(ofRow: row, in: tree)
        try app.movePointer(to: y)
        app.model.folderList = try folderList(rows: 5_000)
        await app.settle()
        try #require(tree.row(forItem: item) == row + 1, "a folder was found above it")
        #expect(app.frame(ofRow: row + 1, in: tree) == before)
    }

    /// The row under the pointer can't stay then, because nothing is above the first one.
    @Test func aFolderGoneAboveThePointerLeavesNoGapAtTheStart() async throws {
        let app = try await openApp(folders: 5_000, collections: 1)
        defer { app.close() }
        let area = try #require(try app.folderTree().enclosingScrollView)
        let start = area.contentView.bounds.minY
        try app.movePointer(to: app.sidebarHeight - 200)
        app.model.folderList = app.model.folderList.without(1)
        await app.settle()
        #expect(area.contentView.bounds.minY == start)
    }

    /// What watches the pointer reaches a little above the line.
    @Test(.enabled(if: PretendWindow.wheelScrolls, "The display is asleep")) func whatIsAboveTheLineGetsTheWheelAndTheClicks() async throws {
        let app = try await openApp(folders: 5_000, collections: 170)
        defer { app.close() }
        let tree = try app.folderTree()
        try await app.scroll(tree, to: 2_000)
        let area = try #require(tree.enclosingScrollView)
        let before = area.contentView.bounds.minY
        let point = NSPoint(x: 100, y: try app.line() + 2)
        try #require(try app.view(atHeight: point.y) as? PaneEdgeView).scrollWheel(with: try app.scroll(at: point))
        // A wheel that counts lines scrolls smoothly, so not at once.
        await waitUntil { area.contentView.bounds.minY > before }

        app.model.sidebar.showsCollections = false
        await app.settle()
        let edge = area.convert(area.bounds, to: nil).minY
        try #require(edge < 40, "only the collections' heading is below it")
        let view = try #require(try app.view(atHeight: edge + 1.5))
        #expect(view.isDescendant(of: area), "\(view)")
    }

    /// Rows above the first one in view, and also when that one is only just below the heading.
    @Test func foldersFoundAboveDoNotMoveTheRowsInView() async throws {
        let app = try await openApp(folders: 5_000, collections: 1)
        defer { app.close() }
        let tree = try app.folderTree()
        for start in [CGFloat(80), 2_400] {
            let area = try #require(tree.enclosingScrollView)
            area.contentView.scroll(to: NSPoint(x: 0, y: start - area.contentInsets.top))
            area.reflectScrolledClipView(area.contentView)
            await app.settle()
            let before = try app.firstRowInView(of: tree)
            let item = tree.item(atRow: tree.row(at: tree.convert(NSPoint(x: before.midX, y: before.midY), from: nil)))
            app.model.folderList = try folderList(rows: 5_000).without(start == 80 ? 1 : 2)
            await app.settle()
            #expect(app.frame(ofRow: tree.row(forItem: item), in: tree) == before, "\(start)")
        }
    }

    // MARK: - The line

    @Test func theLineFollowsThePointer() async throws {
        let app = try await openApp(folders: 13, collections: 3)
        defer { app.close() }
        let start = try app.line()
        try #require(start == smallest)
        try await app.dragLine(by: 40)
        #expect(try app.line() == start + 40)
        try await app.dragLine(by: 1_000)
        #expect(try app.line() == app.sidebarHeight - smallest)
        #expect(app.edge?.cursor == .rowResize(directions: .down))
        try await app.dragLine(by: -1_000)
        #expect(try app.line() == smallest)
        #expect(app.edge?.cursor == .rowResize(directions: .up))

        // The lists don't move it any more.
        try await app.dragLine(by: 60)
        let tree = try app.folderTree()
        tree.expandItem(tree.item(atRow: 1))
        try app.model.addCollection("Zoo")
        await app.model.readCollections()
        await app.settle()
        #expect(try app.line() == smallest + 60)

        try await app.doubleClickLine()
        #expect(try app.line() == 27 + 4 * 24 + 10)
        #expect(try !app.isEnabled(automatic))
    }

    /// The pointer is on the line then, which counts as over the collections.
    @Test func aDoubleClickSharesTheHeightAlsoUnderAPointerThatRests() async throws {
        let app = try await openApp(folders: 13, collections: 3)
        defer { app.close() }
        try await app.dragLine(by: 100)
        try app.movePointer(to: app.line())
        try await app.doubleClickLine()
        #expect(try app.line() == smallest)
        #expect(app.model.sidebar.chosen == nil)
    }

    /// There is nothing to go back from, so it is no double-click.
    @Test func aQuickSecondPressDragsALineThatNobodyMoved() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let (edge, start) = (try #require(app.edge), try app.line())
        edge.mouseDown(with: try app.mouse(.leftMouseDown, y: start))
        edge.mouseUp(with: try app.mouse(.leftMouseUp, y: start))
        edge.mouseDown(with: try app.mouse(.leftMouseDown, y: start, clicks: 2))
        edge.mouseDragged(with: try app.mouse(.leftMouseDragged, y: start - 40))
        edge.mouseUp(with: try app.mouse(.leftMouseUp, y: start - 40))
        await app.settle()
        #expect(try app.line() == start - 40)
    }

    @Test func goingBackToWhereTheDragBeganChoosesNothing() async throws {
        let app = try await openApp(folders: 5, collections: 170)
        defer { app.close() }
        let start = try app.line()
        try await app.dragLine(by: -30, 0)
        #expect(try !app.isEnabled(automatic))
        let tree = try app.folderTree()
        tree.expandItem(tree.item(atRow: 1))
        await app.settle()
        #expect(try app.line() == start - 48)
    }

    /// The edge lies over both lists, and is only as high as it has to be.
    @Test func theEdgeTakesNoOtherClicks() async throws {
        let app = try await openApp(folders: 13, collections: 170)
        defer { app.close() }
        let line = try app.line()
        for (distance, isEdge) in [(-6.0, false), (-3, true), (0, true), (3, true), (5, false)] {
            #expect(try app.view(atHeight: line + distance) is PaneEdgeView == isEdge, "\(distance)")
        }
    }

    @Test func thePlaceIsRemembered() async throws {
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let size = NSSize(width: 960, height: 700)
        let app = try await openApp(folders: 13, collections: 3, size: size, defaults: defaults)
        try await app.dragLine(by: 100)
        let place = smallest + 100
        try #require(try app.line() == place)

        // Without the list, there is nothing to divide.
        try await app.pressHeading("Hide Collections")
        #expect(app.edge == nil)
        #expect(try app.frame(app.folderTree()).minY == 27)
        for title in [toCollections, toFolders, automatic] { #expect(try !app.isEnabled(title), "\(title)") }
        try await app.pressHeading("Show Collections")
        #expect(try app.line() == place)

        let start = try app.gridFrame().minX
        try await app.toggleSidebar(photosStartAt: 0)
        for title in [toCollections, toFolders, automatic] { #expect(try !app.isEnabled(title), "\(title)") }
        try await app.toggleSidebar(photosStartAt: start)
        #expect(try app.line() == place)
        app.close()

        let next = try await openApp(folders: 13, collections: 3, size: size, defaults: defaults)
        defer { next.close() }
        #expect(try next.line() == place)
        try await next.doubleClickLine()
        #expect(SidebarDivision(defaults: defaults).chosen == nil)
    }

    @Test func aLowWindowMovesTheLineForTheTimeBeing() async throws {
        let app = try await openApp(folders: 13, collections: 170, size: NSSize(width: 960, height: 900))
        defer { app.close() }
        try await app.dragLine(by: 100)
        let place = try app.line()
        try #require(place > 600)
        await app.resize(to: HostedApp.smallest)
        #expect(try app.line() == 500 - smallest)
        // Trying to give the collections more there, or going back to where the drag began, chooses nothing.
        try await app.dragLine(by: 30)
        #expect(try !app.isEnabled(toCollections))
        await app.resize(to: NSSize(width: 960, height: 900))
        #expect(try app.line() == place)
    }

    @Test func theLineMovesWithoutTheMouse() async throws {
        let app = try await openApp(folders: 13, collections: 3)
        defer { app.close() }
        let edge = try #require(app.edge)
        #expect(edge.accessibilityRole() == .splitter)
        #expect(edge.accessibilityValueDescription() == "109 points")
        #expect(edge.accessibilityMinValue() as? Double == 109)
        #expect(edge.accessibilityMaxValue() as? Double == 391)
        #expect(try !app.isEnabled(toFolders))
        #expect(try !app.isEnabled(automatic))
        try await app.chooseInMenu(toCollections)
        #expect(try app.line() == smallest + 24)
        #expect(edge.accessibilityPerformIncrement())
        await app.settle()
        #expect(try app.line() == smallest + 48)
        try await app.chooseInMenu(toFolders)
        #expect(try app.line() == smallest + 24)
        try await app.chooseInMenu(automatic)
        #expect(try app.line() == smallest)
        #expect(!edge.accessibilityPerformDecrement())
    }
}

@MainActor
@Test(arguments: ["abc" as any Sendable, Double.nan, Double.infinity, [1, 2], -5.0, 0] as [any Sendable])
func aSavedPlaceThatMakesNoSenseIsNone(saved: any Sendable) throws {
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let division = SidebarDivision(defaults: defaults)
    division.available = 500
    division.step(1)
    let key = try #require(defaults.persistentDomain(forName: name)?.keys.first)
    defaults.set(saved, forKey: key)
    #expect(SidebarDivision(defaults: defaults).chosen == nil)
}

/// While a window opens, a list can be lower than the selected row in it.
@MainActor
@Test func aListLowerThanItsRowsIsSafe() {
    let controller = OutlineTreeController<Int>()
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView?.addSubview(controller.scrollView)
    controller.setNodes((0..<50).map { OutlineNodeSnapshot(id: $0, title: "Folder \($0)", detail: nil, children: []) })
    controller.setSelection([3])
    for height in [400.0, 10, 1, 400] {
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 260, height: height)
        controller.scrollView.layoutSubtreeIfNeeded()
    }
    #expect(controller.selectedIDs == [3])
}

/// The layout asks for these numbers while a window opens, when it can have any height.
@Test func theShareIsNeverNegative() {
    for height in [0.0, 50.0, 150.0, 500.0] {
        for folders in [36.0, 120_000.0] {
            for collections in [36.0, 4_080.0] {
                #expect(SidebarShare.shared(in: height, folders: folders, collections: collections) >= SidebarShare.smallest)
            }
        }
    }
}

private extension FolderList {
    /// As if this folder of the root were gone, with what is in it.
    func without(_ number: Int) -> FolderList {
        let id = Int64(1 + number)
        return FolderList(rows: rows.filter { $0.folder.id != id && $0.folder.parentID != id }, previous: self)
    }
}

@MainActor
private extension HostedApp {
    /// All that VoiceOver reads in the window.
    func names() -> [String] { (try? namesInVoiceOverOrder()) ?? [] }

    /// A mouse wheel that turns up by many lines.
    func wheelUp() throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 200, wheel2: 0, wheel3: 0))
        // Without the modifier keys that someone holds down on this Mac right now.
        event.flags = []
        return try #require(NSEvent(cgEvent: event))
    }

    /// Into the middle of the collections, or to the photos.
    func movePointer(overCollections isOver: Bool) throws {
        try movePointer(to: isOver ? line() / 2 : sidebarHeight / 2, x: isOver ? 100 : 500)
    }

    /// Tells the sidebar whether the pointer is over it and over its collections, as macOS does.
    func movePointer(to y: CGFloat, x: CGFloat = 100) throws {
        try window.movePointer(to: NSPoint(x: x, y: y), over: views(PointerAreaView.self))
    }
}
#endif
