// Rule: Both lists stay as I left them, in features/browsing/shared-sidebar.feature, with AppKit's rows
// but without a window. StaysOpenTests has it in the window.
import AppKit
import Testing
@testable import ChidoriApp

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, unlisted: Bool = false, _ children: [Node] = []) -> Node {
    Node(id: id, title: "Folder \(id)", detail: nil, mayHaveChildren: unlisted, children: children)
}

/// 1(2(3(4)), 5(6))
private let tree = [node(1, [node(2, [node(3, [node(4)])]), node(5, [node(6)])])]

/// A tree whose memory outlasts its views, as if it were in the settings.
@MainActor
private final class Views {
    let memory = OutlineMemory<Int>()
    private(set) var controller: OutlineTreeController<Int>
    var list: NSOutlineView { controller.outlineView }

    init(_ nodes: [Node], open: [Int]? = nil) {
        if let open { memory.begin(with: open) }
        controller = OutlineTreeController(memory: memory)
        controller.setNodes(nodes)
    }

    /// What closing the window and opening it again does.
    func makeNew(_ nodes: [Node] = tree) {
        controller = OutlineTreeController(memory: memory)
        controller.setNodes(nodes)
    }

    /// The folders in the rows, from top to bottom.
    var rows: [Int] {
        (0..<list.numberOfRows).compactMap { (list.item(atRow: $0) as? OutlineNodeBox<Int>)?.id }
    }

    private func item(_ id: Int) throws -> Any {
        let row = try #require(controller.row(for: id), "\(id) has no row")
        return try #require(list.item(atRow: row))
    }

    func open(_ id: Int) throws { list.expandItem(try item(id)) }
    func close(_ id: Int) throws { list.collapseItem(try item(id)) }

    /// What AppKit calls for an Option-click on the triangle of an open row, and for ⌥←.
    func closeInside(_ id: Int) throws { list.collapseItem(try item(id), collapseChildren: true) }

    /// Only the controller gets it, and doesn't look at it.
    private let session = unsafeBitCast(NSObject(), to: NSDraggingSession.self)

    func beginDrag(of id: Int) throws {
        controller.outlineView(list, draggingSession: session, willBeginAt: .zero, forItems: [try item(id)])
    }

    func endDrag() {
        controller.outlineView(list, draggingSession: session, endedAt: .zero, operation: [])
    }
}

@MainActor
@Test func aNewViewHasTheSameOpen() throws {
    let views = Views(tree)
    #expect(views.rows == [1, 2, 5], "the first time")
    try views.open(5)
    try views.open(2)
    try views.open(3)
    try views.close(2)
    views.makeNew()
    #expect(views.rows == [1, 2, 5, 6])
    try views.open(2)
    #expect(views.rows == [1, 2, 3, 4, 5, 6], "what was open inside is as before")
    try views.close(1)
    views.makeNew()
    #expect(views.rows == [1], "also the top level")
}

@MainActor
@Test func onlyTheWayToWhatIsSelectedOpens() {
    let views = Views(tree, open: [])
    #expect(views.rows == [1])
    views.controller.syncSelectionFromBinding([3])
    #expect(views.rows == [1, 2, 3, 5])
}

/// A tree gets its folders bit by bit, and some are missing for now. Neither is the user's doing.
@MainActor
@Test(arguments: [false, true])
func aFolderThatIsNotThereYetOpensOnceItIs(reloads: Bool) throws {
    let views = Views([node(1)], open: [1, 2, 3])
    #expect(views.rows == [1])
    views.controller.setNodes([node(1, [node(2)])])
    #expect(views.rows == [1, 2])
    // Another order makes the tree reload completely.
    let others = reloads ? [[node(8), node(9)], [node(9), node(8)]] : [[], []]
    views.controller.setNodes([node(1, [node(2, [node(3, [node(4)])])] + others[0])])
    #expect(views.rows.prefix(4) == [1, 2, 3, 4])

    views.controller.setNodes([node(1, [node(5, [node(6)])] + others[1])])
    #expect(views.rows.prefix(2) == [1, 5])
    views.controller.setNodes([node(1, tree[0].children + others[0])])
    #expect(views.rows.prefix(5) == [1, 2, 3, 4, 5], "5 is new, so it is closed")
    // Also in a folder that is closed meanwhile.
    try views.close(1)
    views.controller.setNodes([node(1, others[1])])
    views.controller.setNodes([node(1, tree[0].children + others[0])])
    #expect(views.rows == [1])
    try views.open(1)
    #expect(views.rows.prefix(5) == [1, 2, 3, 4, 5])
}

@MainActor
@Test(arguments: ["at once", "after a reload", "in a new view"])
func afterAnOptionClickEverythingInsideStaysClosed(when: String) throws {
    let views = Views(tree, open: [1, 2, 3, 5])
    // AppKit leaves what is open in a closed folder as it is.
    try views.close(2)
    try views.closeInside(1)
    #expect(views.rows == [1])
    switch when {
    case "at once": break
    case "after a reload": views.controller.setNodes([node(9), tree[0]])
    default: views.makeNew()
    }
    try views.open(1)
    #expect(views.rows.suffix(3) == [1, 2, 5])
    try views.open(2)
    #expect(views.rows.suffix(4) == [1, 2, 3, 5])
    #expect(views.memory.openIDs == [1, 2])

    // An ordinary click keeps what is open inside.
    try views.open(3)
    try views.close(1)
    if when != "at once" { views.makeNew() }
    try views.open(1)
    #expect(views.rows.suffix(5) == [1, 2, 3, 4, 5])
}

/// AppKit opens a row that a drag rests on. If nothing is dropped, it closes all of them a moment after the
/// drag, the inner ones first (tried on 2026-12-29 with a made-up drag, macOS 27.4).
@MainActor
@Test(arguments: [false, true])
func whatADragOpensStaysOpenOnlyAfterADrop(drops: Bool) throws {
    let views = Views(tree, open: [1, 5])
    try views.beginDrag(of: 6)
    try views.open(2)
    try views.open(3)
    #expect(views.rows == [1, 2, 3, 4, 5, 6])
    #expect(views.memory.lastingIDs == [1, 5])
    let closes = views.list.shouldCollapseAutoExpandedItems(forDeposited: drops)
    #expect(closes != drops, "what AppKit does by itself")
    views.endDrag()
    if closes {
        #expect(views.memory.lastingIDs == [1, 5])
        try views.close(3)
        try views.close(2)
    }
    #expect(views.memory.openIDs == (drops ? [1, 2, 3, 5] : [1, 5]))
    #expect(views.memory.lastingIDs == views.memory.openIDs)
}

/// It closes again if that fails.
@MainActor
@Test(arguments: [false, true])
func aFolderIsKeptOpenOnceItsSubfoldersAreFound(succeeds: Bool) async throws {
    let nodes = [node(1, [node(2, unlisted: true)])]
    let views = Views(nodes)
    let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
    views.controller.onExpand = { _ in
        for await found in answers { return found }
        return false
    }
    try views.open(2)
    #expect(views.memory.openIDs == [1, 2])
    #expect(views.memory.lastingIDs == [1])
    answer.yield(succeeds)
    await waitUntil { !views.controller.childSearch.isRunning(for: 2) }
    #expect(views.memory.lastingIDs == (succeeds ? [1, 2] : [1]))
    #expect(views.memory.openIDs == views.memory.lastingIDs)
}

/// Reading folders on the NAS because they were open the last time could take minutes.
@MainActor
@Test func nothingIsLookedForBecauseItWasOpen() async {
    let memory = OutlineMemory<Int>()
    memory.begin(with: [1, 2, 3])
    let controller = OutlineTreeController(memory: memory)
    var asked: [Int] = []
    controller.onExpand = {
        asked.append($0)
        return true
    }
    controller.setNodes([node(1, unlisted: true, [node(2, unlisted: true, [node(3, unlisted: true)])])])
    controller.syncSelectionFromBinding([3])
    #expect(controller.isExpanded(2) && !controller.isExpanded(3))
    for _ in 0..<20 { await Task.yield() }
    #expect(asked.isEmpty)
}

/// The view begins at its first row each time.
@MainActor
@Test func aNewViewShowsWhatIsSelected() {
    let nodes = [node(1, (2..<200).map { node($0) })]
    let views = Views(nodes)
    for _ in 1...2 {
        let window = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = views.controller.scrollView
        views.controller.syncSelectionFromBinding([150])
        window.layoutIfNeeded()
        #expect(views.list.rows(in: views.list.visibleRect).contains(149))
        views.makeNew(nodes)
    }
}
