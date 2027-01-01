// Close Other Folders and Close All Folders, and the same in the other two trees (#1013).
import AppKit
import ChidoriDomain
import SwiftUI
import Testing
@testable import ChidoriApp

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, _ children: [Node] = []) -> Node {
    Node(id: id, title: "Folder \(id)", detail: nil, children: children)
}

/// 1(2(3(4)), 5(6), 7(8))
private let tree = [node(1, [node(2, [node(3, [node(4)])]), node(5, [node(6)]), node(7, [node(8)])])]
private let parents = [2: 1, 3: 2, 4: 3, 5: 1, 6: 5, 7: 1, 8: 7]

@MainActor
private final class ClosingTree {
    let memory = OutlineMemory<Int>()
    let controller: OutlineTreeController<Int>
    let nodes: [Node]
    /// What the user selected, and what was looked for.
    private(set) var selections: [[Int]] = []
    private(set) var listed: [Int] = []

    init(_ nodes: [Node] = tree, open: [Int] = [1, 2, 3, 5, 7]) {
        self.nodes = nodes
        memory.begin(with: open)
        controller = OutlineTreeController(memory: memory)
        controller.onSelectionChange = { [weak self] in self?.selections.append($0) }
        controller.onExpand = { [weak self] in
            self?.listed.append($0)
            return true
        }
        controller.setNodes(nodes)
    }

    var rows: [Int] {
        let list = controller.outlineView
        return (0..<list.numberOfRows).compactMap { (list.item(atRow: $0) as? OutlineNodeBox<Int>)?.id }
    }

    func items(open: Int? = nil, clicked: Int? = nil, keepsTopLevel: Bool = true) -> [OutlineMenuItem] {
        OutlineClosing(
            name: "Folders", nodes: nodes, memory: memory, parent: { parents[$0] }, openID: open, clickedID: clicked,
            keepsTopLevel: keepsTopLevel
        ).items
    }

    func click(_ id: Int, isOpen: Bool) throws {
        let row = try #require(controller.row(for: id))
        let item = controller.outlineView.item(atRow: row)
        if isOpen { controller.outlineView.expandItem(item) } else { controller.outlineView.collapseItem(item) }
    }
}

@MainActor
@Test func closingOthersLeavesTheOpenFolderAndTheWayToIt() async throws {
    let tree = ClosingTree()
    tree.controller.syncSelectionFromBinding([3])
    // The row that was clicked only stays in view.
    tree.items(open: 3, clicked: 6)[0].action()
    #expect(tree.rows == [1, 2, 3, 4, 5, 7])
    #expect(tree.controller.selectedIDs == [3])
    #expect(tree.memory.lastingIDs == [1, 2, 3])
    #expect(tree.items(open: 3).map(\.isEnabled) == [false, true])
    #expect(tree.items(open: 3)[0].help == "Nothing else is open in this list.")
    for _ in 0..<20 { await Task.yield() }
    #expect(tree.listed.isEmpty && tree.selections.isEmpty)
}

@MainActor
@Test func closingAllHidesTheOpenFolderAndSelectsNothingElse() async throws {
    let tree = ClosingTree()
    tree.controller.syncSelectionFromBinding([3])
    // What is open in a closed one closes too, which AppKit would open again with it.
    try tree.click(2, isOpen: false)
    tree.items(open: 3)[1].action()
    #expect(tree.rows == [1, 2, 5, 7])
    #expect(tree.controller.selectedIDs.isEmpty && tree.selections.isEmpty)
    #expect(tree.memory.lastingIDs == [1])
    #expect(tree.items(open: 3).map(\.isEnabled) == [false, false])

    try tree.click(2, isOpen: true)
    #expect(tree.rows == [1, 2, 3, 5, 7])
    #expect(tree.controller.selectedIDs == [3], "it is still the open folder")
    #expect(tree.items(open: 3).map(\.isEnabled) == [false, true])
}

/// The collections and the keywords have many at the top level.
@MainActor
@Test func withoutARootFolderTheTopLevelClosesToo() {
    let tree = ClosingTree([node(2, [node(3, [node(4)])]), node(5, [node(6)])], open: [2, 3, 5])
    #expect(tree.items(keepsTopLevel: false).map(\.isEnabled) == [false, true], "there is no way to anything")
    tree.items(clicked: 3, keepsTopLevel: false)[0].action()
    #expect(tree.rows == [2, 3, 4, 5], "nothing is open, so it is about the clicked one")
    tree.items(keepsTopLevel: false)[1].action()
    #expect(tree.rows == [2, 5])
    #expect(tree.memory.lastingIDs.isEmpty)
}

@MainActor
@Test(arguments: [true, false])
func whatIRightClickedStaysWhereItIs(isItsFolder: Bool) throws {
    // 1(100(1000...1009), 101(1010...1019), ...)
    let nodes = [node(1, (100..<200).map { id in node(id, (0..<10).map { node(id * 10 + $0) }) })]
    let tree = ClosingTree(nodes, open: [1] + Array(100..<200))
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 260, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = tree.controller.scrollView
    window.layoutIfNeeded()
    let list = tree.controller.outlineView
    func place(_ id: Int) throws -> CGFloat {
        list.rect(ofRow: try #require(tree.controller.row(for: id))).minY - list.visibleRect.minY
    }
    let clicked = isItsFolder ? 150 : 1_505
    tree.controller.show(clicked)
    window.layoutIfNeeded()
    let before = try place(clicked)
    tree.items(clicked: clicked)[1].action()
    window.layoutIfNeeded()
    #expect(tree.rows == [1] + Array(100..<200))
    // The folder takes the place of what was in it.
    #expect(abs(try place(150) - before) < 1)
    #expect(tree.memory.idsInView().contains(150))
}

@MainActor
@Test func theTreesHaveTheItemsInTheirMenus() {
    let deletes = OutlineMenuItem(title: "Delete…", isEnabled: true, startsGroup: true)
    for (items, titles) in [
        ([OutlineMenuItem(title: "Index", isEnabled: true)], ["Index", "-", "Close Other Folders", "Close All Folders"]),
        ([OutlineMenuItem(title: "Move", isEnabled: true), deletes],
         ["Move", "Close Other Folders", "Close All Folders", "-", "Delete…"]),
    ] {
        let tree = ClosingTree()
        tree.controller.menuItems = { _ in items }
        tree.controller.closingItems = { tree.items(clicked: $0) }
        #expect(menuTitles(tree.controller.menu(forClickedRow: 1)) == titles)
    }
}

/// In the menu bar, with the words and the way of each tree.
@MainActor
@Test func theMenuBarFollowsWhatIsOpen() async throws {
    let model = PreviewFixtures.makeCollectionsModel()
    model.expandsCollections = true
    let tree = try #require(model.collections.tree)
    let inner = try #require(tree.collections.first { $0.folderID != nil })
    let holder = CollectionRowID.folder(try #require(inner.folderID))
    let memory = model.collections.memory
    memory.begin(with: [])
    let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
    let all = "Close All Collection Folders"
    #expect(menuTitles(menu).filter { $0.hasPrefix("Close") } == [
        "Close Other Folders", "Close All Folders", "Close Other Collection Folders", all,
    ])
    memory.change(tree.folders.map { .folder($0.id) }, isOpen: true)
    await waitUntil { grayItems(menu)[all] == nil }
    #expect(grayItems(menu)[all] == nil)

    model.closingCollections(clicked: .collection(inner.id)).items[0].action()
    let way = tree.path(ofFolder: inner.folderID).map { CollectionRowID.folder($0.id) }
    #expect(memory.openIDs == Set(way) && memory.openIDs.contains(holder))
    model.closingCollections().items[1].action()
    #expect(memory.openIDs.isEmpty)
    await waitUntil { grayItems(menu)[all] != nil }
    #expect(grayItems(menu)[all] == "Everything in this list is closed.")
}
