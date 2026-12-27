// Scenarios: features/collections/move-smart-collections.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Trips(Asia(Japan)), Europe(Rome) and Italy.
@MainActor
private struct Rows {
    let model = PreviewFixtures.makeModel()
    let trips, asia, europe: Int64
    let japan, rome, italy: Int64

    init() async throws {
        trips = try model.addCollectionFolder("Trips")
        asia = try model.addCollectionFolder("Asia", in: trips)
        europe = try model.addCollectionFolder("Europe")
        japan = try model.addCollection("Japan", in: asia)
        rome = try model.addCollection("Rome", in: europe)
        italy = try model.addCollection("Italy")
        await model.readCollections()
        try #require(model.collectionRows == ["Europe(Rome)", "Trips(Asia(Japan))", "Italy"])
    }
}

@MainActor
private extension AppModel {
    /// The places in the menu for a row, with a check mark at the one where it is.
    func places(for row: CollectionRowID) throws -> [String] {
        let menu = try #require(collectionMenu(for: [row]).first { $0.title == "Move to" }).submenu
        #expect(menu.allSatisfy { $0.isChecked == !$0.isEnabled })
        return menu.map { ($0.isChecked ? "✓ " : "") + $0.title }
    }

    func moveByMenu(_ row: CollectionRowID, to path: String) async throws {
        try #require(collectionMenu(for: [row]).first { $0.title == "Move to" }).submenu.choose(path)
        await newestChange?.value
    }
}

@MainActor
@Test(arguments: [false, true], ["context menu", "Library menu"])
func somethingGoesIntoAnotherFolder(isFolder: Bool, way: String) async throws {
    let rows = try await Rows()
    let model = rows.model
    let row: CollectionRowID = isFolder ? .folder(rows.europe) : .collection(rows.italy)
    let shown = model.folderContents?.snapshot
    if way == "context menu" {
        try await model.moveByMenu(row, to: "Trips/Asia")
    } else {
        func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
        #expect(grayItems(library())["Move Smart Collection to"] != nil, "none is highlighted")
        model.sidebar.showsCollections = false
        model.collections.highlighted = row
        let title = isFolder ? "Move Collection Folder to" : "Move Smart Collection to"
        let menu = library()
        #expect(grayItems(menu)[title] == nil)
        #expect(checkedItems(in: title, of: menu) == ["Top Level"])
        let targets = model.collections.targets(for: try #require(model.collections.entry(row)))
        let items = OffscreenWindow(VStack { MoveCollectionItems(model: model, targets: targets) })
        defer { items.close() }
        try #require(items.pressCheckBox("Trips/Asia"))
        await waitUntil { model.newestChange != nil }
        await model.newestChange?.value
    }
    #expect(model.collectionRows == (isFolder
        ? ["Trips(Asia(Europe(Rome), Japan))", "Italy"] : ["Europe(Rome)", "Trips(Asia(Italy, Japan))"]))
    #expect(model.collections.highlighted == row && model.sidebar.showsCollections)
    #expect(model.spokenText?.text == "Moved “\(isFolder ? "Europe" : "Italy")” into “Trips/Asia”")
    #expect(model.folderContents?.snapshot == shown)
    if way == "context menu" {
        try await model.moveByMenu(row, to: "Top Level")
        #expect(model.collectionRows == ["Europe(Rome)", "Trips(Asia(Japan))", "Italy"])
        #expect(model.spokenText?.text == "Moved “\(isFolder ? "Europe" : "Italy")” to the top level")
    }
}

@MainActor
@Test func theMenuHasThePlacesThatFit() async throws {
    let rows = try await Rows()
    let model = rows.model
    #expect(try model.places(for: .collection(rows.italy)) == ["✓ Top Level", "Europe", "Trips", "Trips/Asia"])
    #expect(try model.places(for: .folder(rows.trips)) == ["✓ Top Level", "Europe"])
    #expect(try model.places(for: .folder(rows.asia)) == ["Top Level", "Europe", "✓ Trips"])

    let other = PreviewFixtures.makeModel()
    let alone = CollectionRowID.collection(try other.addCollection("Italy"))
    await other.readCollections()
    let item = try #require(other.collectionMenu(for: [alone]).first { $0.title == "Move to" })
    #expect(!item.isEnabled && item.help == "Make a collection folder first.")
    let only = CollectionRowID.folder(try other.addCollectionFolder("Trips"))
    await other.readCollections()
    #expect(try #require(other.collectionMenu(for: [only]).first { $0.title == "Move to" }).isEnabled == false)
    #expect(try other.places(for: alone) == ["✓ Top Level", "Trips"])
}

@MainActor
@Test(arguments: [false, true])
func theOpenOneStaysOpenWithItsPhotosWhenItIsMoved(isFolder: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .random)
    defer { browser.remove() }
    let model = browser.model
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let europe = try browser.writer.createCollectionFolder(named: CollectionName("Europe"), inFolder: nil).id
    let id = try await browser.create("Photos", .kind(.photo), in: europe)
    await model.openCollection(id)
    try browser.requireOpen("Photos")
    let (shown, revision) = (browser.shown, model.folderSnapshotRevision)
    model.selectItem(shown[3])
    let changes = browser.comparison.changeCount
    try await model.moveByMenu(isFolder ? .folder(europe) : .collection(id), to: "Trips")
    #expect(model.collectionRows == (isFolder ? ["Trips(Europe(Photos))"] : ["Europe", "Trips(Photos)"]))
    #expect(model.openName == "Photos" && model.openContents != nil && model.selectedSource == .collection(id))
    #expect(browser.shown == shown && model.selectedItemID == shown[3])
    #expect(model.folderSnapshotRevision == revision, "the photos aren't read again")
    #expect(browser.comparison.changeCount == changes, "nor compared")
    // The details ask with what is open.
    guard case .collection(let open)? = model.folderContents?.opened else {
        Issue.record("no smart collection is open")
        return
    }
    #expect(model.collections.path(of: open) == (isFolder ? "Trips/Europe/Photos" : "Trips/Photos"))
}

@MainActor
@Test func aNameThatIsTakenThereKeepsItWhereItIs() async throws {
    let rows = try await Rows()
    let model = rows.model
    try model.addCollection("ITALY", in: rows.trips)
    try model.addCollection("asia")
    await model.readCollections()
    let before = model.collectionRows
    try await model.moveByMenu(.collection(rows.italy), to: "Trips")
    let message = "“Italy” wasn't moved. There is already a smart collection named “ITALY” in “Trips”."
    #expect(model.collections.error?.userMessage == message)
    #expect(model.spokenText?.text == "Problem: \(message)")
    try await model.moveByMenu(.folder(rows.asia), to: "Top Level")
    #expect(model.collections.error?.userMessage
        == "“Asia” wasn't moved. There is already a smart collection named “asia” at the top level.")
    #expect(model.collectionRows == before)
    // The message goes once the user goes on.
    try await model.moveByMenu(.folder(rows.asia), to: "Europe")
    #expect(model.collections.error == nil)
}

@MainActor
@Test(arguments: ["the place", "the collection", "the folder", "into itself"])
func aMoveThatIsNoLongerPossibleSaysWhy(why: String) async throws {
    let rows = try await Rows()
    let (model, catalog) = (rows.model, try rows.model.collectionWriter)
    let row: CollectionRowID = ["the place", "the collection"].contains(why)
        ? .collection(rows.italy) : .folder(rows.europe)
    let item = try #require(model.collectionMenu(for: [row]).first { $0.title == "Move to" })
    // Behind the window's back.
    let reason: String
    switch why {
    case "the place":
        try catalog.moveSmartCollection(rows.japan, toFolder: nil)
        try catalog.deleteCollectionFolder(rows.asia, expecting: CollectionFolderContents(folderIDs: [rows.asia], collectionIDs: []))
        reason = "The collection folder that it should go into was deleted."
    case "the collection":
        try catalog.deleteSmartCollection(rows.italy)
        reason = "It was deleted."
    case "the folder":
        try catalog.deleteCollectionFolder(
            rows.europe, expecting: CollectionFolderContents(folderIDs: [rows.europe], collectionIDs: [rows.rome]))
        reason = "It was deleted."
    default:
        try catalog.moveCollectionFolder(rows.trips, toFolder: rows.europe)
        reason = "A collection folder can't go into itself or one inside it."
    }
    let after = try catalog.collectionTree()
    try item.submenu.choose("Trips/Asia")
    await model.newestChange?.value
    let name = row == .folder(rows.europe) ? "Europe" : "Italy"
    #expect(model.collections.error?.userMessage == "“\(name)” wasn't moved. \(reason)")
    #expect(try catalog.collectionTree() == after)
    #expect(model.collections.tree == after, "the list has caught up")
}

@MainActor
@Test(arguments: [false, true])
func quittingWaitsForAMove(isRefused: Bool) async throws {
    let rows = try await Rows()
    let model = rows.model
    if isRefused { try model.addCollection("italy", in: rows.trips) }
    model.move(.collection(rows.italy), to: rows.trips)
    var answers: [Bool] = []
    let isWaiting = !model.canQuit { answers.append($0) }
    try #require(isWaiting)
    await waitUntil { !answers.isEmpty }
    #expect(answers == [!isRefused])
    #expect(try model.collectionWriter.collectionTree().collection(id: rows.italy).folderID == (isRefused ? nil : rows.trips))
}

@MainActor
@Test func theEditorMovesTooAndLooksForTheNameThere() async throws {
    let rows = try await Rows()
    let model = rows.model
    try model.addCollection("Italy", in: rows.trips)
    try model.addCollection("Spain")
    await model.readCollections()
    await model.editRules(of: try #require(model.collections.collection(rows.italy)))
    let editor = try #require(model.collections.editor)
    let tree = model.collections.tree
    #expect(editor.folderID == nil && !editor.hasChanges)
    editor.name = "Spain"
    #expect(editor.shownNameProblem(in: tree) != nil)
    editor.folderID = rows.trips
    #expect(editor.shownNameProblem(in: tree) == nil, "free in Trips")
    editor.name = "Italy"
    #expect(editor.shownNameProblem(in: tree) == "There is already a smart collection named “Italy”.")
    #expect(editor.hasChanges)
    editor.folderID = rows.europe
    model.saveEditedCollection()
    await model.newestChange?.value
    #expect(model.collections.editor == nil)
    #expect(model.collectionRows == ["Europe(Italy, Rome)", "Trips(Asia(Japan), Italy)", "Spain"])
    #expect(try model.collectionWriter.smartCollection(id: rows.italy).folderID == rows.europe)
}

/// Without a choice here, new rules don't take it back to where the sheet found it.
@MainActor
@Test(arguments: ["while the sheet opens", "before I save", "after I chose Save", "I choose another place"])
func anEarlierMoveCountsForTheEditorToo(when: String) async throws {
    let rows = try await Rows()
    let model = rows.model
    // Free only in Trips once Italy is there.
    try model.addCollection("Spain")
    await model.readCollections()
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.move(.collection(rows.italy), to: rows.trips)
    let move = model.newestChange
    let italy = try #require(model.collections.collection(rows.italy))
    if when == "while the sheet opens" {
        gate.open()
        await move?.value
    }
    await model.editRules(of: italy)
    let editor = try #require(model.collections.editor)
    #expect(editor.folderID == (when == "while the sheet opens" ? rows.trips : nil))
    if when == "before I save" {
        gate.open()
        await move?.value
        #expect(editor.folderID == rows.trips && !editor.hasChanges)
        #expect(editor.whyNotSaved(in: model.collections.tree) == nil, "it doesn't take its own name")
        editor.name = "Spain"
        #expect(editor.shownNameProblem(in: model.collections.tree) == nil, "free where it is now")
        editor.name = "Italy"
    }
    if when == "I choose another place" { editor.folderID = rows.europe }
    editor.setRule(DraftRule(.label(.blue)), of: editor.selectedRow)
    model.saveEditedCollection()
    gate.open()
    await model.newestChange?.value
    #expect(model.collections.editor == nil)
    let saved = try model.collectionWriter.smartCollection(id: rows.italy)
    #expect(saved.rules == (try RuleTree(.all([.label(.blue)]))))
    #expect(saved.folderID == (when == "I choose another place" ? rows.europe : rows.trips))
}

/// The sheet for a name knows its new place too.
@MainActor
@Test func anEarlierMoveCountsForAnotherNameToo() async throws {
    let rows = try await Rows()
    let model = rows.model
    try model.addCollection("Spain")
    await model.readCollections()
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.move(.collection(rows.italy), to: rows.trips)
    let move = model.newestChange
    model.askToRename(try #require(model.collections.entry(.collection(rows.italy))))
    let naming = try #require(model.collections.naming)
    #expect(naming.problem(with: "Spain", in: model.collections.tree) != nil)
    gate.open()
    await move?.value
    #expect(naming.problem(with: "Spain", in: model.collections.tree) == nil)
    #expect(naming.problem(with: "asia", in: model.collections.tree) != nil)
}

// MARK: - In the window

/// What AppKit tells a list about a drag. Nothing of it is asked.
@MainActor
private final class Drag: NSObject, @preconcurrency NSDraggingInfo {
    var draggingSource: Any? { nil }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { NSPasteboard(name: .init("chidori-test-drag")) }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

@MainActor
private extension NSOutlineView {
    func row(named name: String) throws -> Int {
        try #require((0..<numberOfRows).first {
            (view(atColumn: 0, row: $0, makeIfNecessary: true) as? OutlineRowCellView)?.titleText == name
        }, "\(name)")
    }

    /// Drags a row as AppKit does: onto another one, or between two of what is in it.
    ///
    /// - Parameter target: Nil for the space between the rows at the top level.
    /// - Returns: Whether the list takes it.
    func drag(_ name: String, onto target: String?, between: Bool = false) throws -> Bool {
        let (source, delegate) = (try #require(dataSource), try row(named: name))
        let dragged = try #require(item(atRow: delegate))
        try #require(source.outlineView?(self, pasteboardWriterForItem: dragged) != nil)
        // Only its delegate gets it, and doesn't look at it.
        let session = unsafeBitCast(NSObject(), to: NSDraggingSession.self)
        source.outlineView?(self, draggingSession: session, willBeginAt: .zero, forItems: [dragged])
        defer { source.outlineView?(self, draggingSession: session, endedAt: .zero, operation: []) }
        let info = Drag()
        let item = try target.map { try #require(self.item(atRow: row(named: $0))) }
        let index = between || target == nil ? 0 : NSOutlineViewDropOnItemIndex
        return source.outlineView?(self, validateDrop: info, proposedItem: item, proposedChildIndex: index) == .move
            && source.outlineView?(self, acceptDrop: info, item: item, childIndex: index) == true
    }
}

extension WindowTests {
    @Test func draggingMovesIntoWhatIsUnderThePointer() async throws {
        let rows = try await Rows()
        let model = rows.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let list = try app.collectionList()
        for folder in ["Europe", "Trips"] { list.expandItem(list.item(atRow: try list.row(named: folder)), expandChildren: true) }
        await app.settle()
        func drop(_ name: String, onto target: String?, between: Bool = false) async throws -> [String]? {
            guard try list.drag(name, onto: target, between: between) else {
                return nil
            }
            await model.newestChange?.value
            await app.settle()
            return model.collectionRows
        }
        // Onto a folder, then onto something in a folder.
        #expect(try await drop("Italy", onto: "Trips") == ["Europe(Rome)", "Trips(Asia(Japan), Italy)"])
        #expect(model.spokenText?.text == "Moved “Italy” into “Trips”")
        #expect(list.selectedRow == (try list.row(named: "Italy")))
        #expect(try await drop("Italy", onto: "Rome") == ["Europe(Italy, Rome)", "Trips(Asia(Japan))"])
        #expect(try await drop("Asia", onto: "Europe", between: true) == ["Europe(Asia(Japan), Italy, Rome)", "Trips"])
        // Between the rows at the top level, and onto a smart collection there.
        #expect(try await drop("Italy", onto: nil) == ["Europe(Asia(Japan), Rome)", "Trips", "Italy"])
        #expect(try await drop("Asia", onto: "Italy") == ["Asia(Japan)", "Europe(Rome)", "Trips", "Italy"])

        // Where it is already, and a folder into itself or what is in it.
        for (name, target) in [("Italy", nil), ("Rome", "Europe"), ("Asia", "Asia"), ("Asia", "Japan")] {
            #expect(try await drop(name, onto: target) == nil, "\(name) onto \(target ?? "the top level")")
        }
        #expect(model.collections.error == nil)
    }

    /// The folder tree has rows that look alike, but they are on the NAS.
    @Test func onlyRowsOfTheListItselfCanBeDragged() async throws {
        let rows = try await Rows()
        let app = await HostedApp(rows.model)
        defer { app.close() }
        let (list, tree) = (try app.collectionList(), try app.folderTree())
        let folder = try #require(tree.item(atRow: 0))
        #expect(tree.dataSource?.outlineView?(tree, pasteboardWriterForItem: folder) == nil)
        let source = try #require(list.dataSource)
        let trips = try #require(list.item(atRow: try list.row(named: "Trips")))
        #expect(source.outlineView?(list, validateDrop: Drag(), proposedItem: trips, proposedChildIndex: -1) == [])
        // Also not after a drag that was given up.
        #expect(try !list.drag("Trips", onto: "Trips"))
        let europe = try #require(list.item(atRow: try list.row(named: "Europe")))
        #expect(source.outlineView?(list, validateDrop: Drag(), proposedItem: europe, proposedChildIndex: -1) == [])
    }

    /// In a closed folder, nobody would find it.
    @Test func theMovedOneIsInViewAlsoInAClosedFolder() async throws {
        let rows = try await Rows()
        let model = rows.model
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        let list = try app.collectionList()
        list.collapseItem(list.item(atRow: try list.row(named: "Trips")))
        model.collections.highlighted = .collection(rows.italy)
        await app.settle()
        try #require(list.numberOfRows == 4 && list.selectedRow == (try list.row(named: "Italy")))
        model.move(.collection(rows.italy), to: rows.trips)
        await model.newestChange?.value
        await app.settle()
        let row = try list.row(named: "Italy")
        #expect(list.selectedRow == row && list.rows(in: list.visibleRect).contains(row))
        // The user can close it again.
        list.collapseItem(list.item(atRow: try list.row(named: "Trips")))
        model.collections.unopenable = [rows.rome]
        await app.settle()
        #expect(list.numberOfRows == 4 - 1)
    }
}
#endif
