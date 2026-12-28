// Covers rows that change while the folder tree is shown, as in "The marks follow while
// indexing runs" in features/browsing/folder-tree.feature.
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

// Steps for "Folder tree stays where I left it while indexing finds more" in
// features/browsing/library-browser.feature.

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, _ detail: String = "Indexed", _ children: [Node] = []) -> Node {
    Node(id: id, title: "Folder \(id)", detail: OutlineDetail(text: detail, dotColor: .gray), children: children)
}

@MainActor
private extension OutlineTreeController<Int> {
    /// The objects AppKit uses for the rows. New objects mean a full reload.
    var rowItems: [ObjectIdentifier] {
        (0..<outlineView.numberOfRows).compactMap { row in
            outlineView.item(atRow: row).map { ObjectIdentifier($0 as AnyObject) }
        }
    }

    /// What each row shows, from top to bottom.
    var rowTexts: [String] {
        (0..<outlineView.numberOfRows).compactMap { row in
            let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true)
            return (cell as? OutlineRowCellView)?.accessibilityLabel()
        }
    }

    /// Like `rowTexts`, but much faster, because it makes no cells.
    var rowItemTexts: [String] {
        (0..<outlineView.numberOfRows).compactMap { row in
            (outlineView.item(atRow: row) as? OutlineNodeBox<Int>)
                .flatMap { box in box.detail.map { "\(box.title), \($0.text)" } }
        }
    }
}

/// What the rows should show when the folders in `expanded` are expanded.
private func texts(of nodes: [Node], expanded: Set<Int>) -> [String] {
    nodes.flatMap { node in
        [node.accessibilityLabel]
            + (expanded.contains(node.id) ? texts(of: node.children, expanded: expanded) : [])
    }
}

@MainActor
@Test func changedFoldersShowTheirNewStateWithoutReloadingTheTree() {
    let controller = OutlineTreeController<Int>()
    controller.setNodes([node(1, "Indexing", [node(2, "Indexing", [node(3)]), node(4)])])
    controller.setExpanded(true, for: 2)
    controller.syncSelectionFromBinding([3])
    var callbacks = 0
    controller.onSelectionChange = { _ in callbacks += 1 }
    let before = controller.rowItems
    #expect(controller.rowTexts.first == "Folder 1, Indexing")

    let changed = [node(1, "Indexed", [node(2, "Indexed", [node(3, "Stale")]), node(4)])]
    controller.setNodes(changed)

    #expect(controller.rowItems == before)
    #expect(controller.rowTexts == texts(of: changed, expanded: [1, 2]))
    #expect(controller.selectedIDs == [3])
    #expect(callbacks == 0)
}

@MainActor
@Test func changedMarkReachesItsRow() {
    func nodes(_ text: String) -> [Node] {
        [Node(id: 1, title: "Folder 1", mark: OutlineMark(symbolName: "circle", text: text), detail: nil, children: [])]
    }
    let controller = OutlineTreeController<Int>()
    controller.setNodes(nodes("Not indexed"))
    let before = controller.rowItems
    #expect(controller.rowTexts == ["Folder 1, Not indexed"])
    controller.setNodes(nodes("Indexed"))
    #expect(controller.rowTexts == ["Folder 1, Indexed"])
    #expect(controller.rowItems == before)
}

@MainActor
@Test func insertedFoldersKeepSelectionAndExpansion() {
    let controller = OutlineTreeController<Int>()
    controller.setNodes([node(1, "", [node(10, "", [node(11)]), node(20), node(30, "", [node(31)])])])
    controller.setExpanded(true, for: 10)
    controller.syncSelectionFromBinding([30])
    var callbacks = 0
    controller.onSelectionChange = { _ in callbacks += 1 }
    let itemsByID = Dictionary(uniqueKeysWithValues: [1, 10, 11, 20, 30].compactMap { id in
        controller.row(for: id).map { (id, controller.rowItems[$0]) }
    })

    let grown = [node(1, "", [
        node(5), // before everything else
        node(10, "", [node(11), node(12, "", [node(13)])]),
        node(20, "", [node(21)]), // the first folder in one that had none
        node(30, "", [node(31), node(32)]), // inside a collapsed folder
        node(40, "", [node(41)]),
    ])]
    controller.setNodes(grown)

    #expect(controller.rowTexts == texts(of: grown, expanded: [1, 10]))
    #expect(controller.selectedIDs == [30])
    #expect(callbacks == 0)
    for (id, item) in itemsByID {
        #expect(controller.row(for: id).map { controller.rowItems[$0] } == item)
    }
    // Every folder that has subfolders now can be expanded.
    for id in [12, 20, 30, 40] {
        controller.setExpanded(true, for: id)
    }
    #expect(controller.rowTexts == texts(of: grown, expanded: [1, 10, 12, 20, 30, 40]))
}

@MainActor
@Test func foldersInsideACollapsedFolderStayExpanded() {
    let controller = OutlineTreeController<Int>()
    controller.setNodes([node(1, "", [node(2, "", [node(3, "", [node(4)])])])])
    controller.setExpanded(true, for: 2)
    controller.setExpanded(true, for: 3)
    controller.setExpanded(false, for: 2)

    let grown = [node(1, "", [node(2, "", [node(3, "", [node(4), node(5)]), node(6)])])]
    controller.setNodes(grown)
    #expect(controller.rowTexts == texts(of: grown, expanded: [1]))
    controller.setExpanded(true, for: 2)
    #expect(controller.rowTexts == texts(of: grown, expanded: [1, 2, 3]))

    // Another order reloads the tree, which must not forget them either.
    controller.setExpanded(false, for: 2)
    let reordered = [node(1, "", [node(2, "", [node(6), node(3, "", [node(5), node(4)])])])]
    controller.setNodes(reordered)
    controller.setExpanded(true, for: 2)
    #expect(controller.rowTexts == texts(of: reordered, expanded: [1, 2, 3]))
}

/// The triangle shows whether there is something to expand.
@MainActor
@Test func disclosureTriangleFollowsTheSubfolders() {
    let controller = OutlineTreeController<Int>()
    let window = makeWindow(for: controller)
    func showsTriangle(_ id: Int) -> Bool? {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let outline = controller.outlineView
        return controller.row(for: id)
            .flatMap { outline.rowView(atRow: $0, makeIfNecessary: true) }
            .map { row in
                row.subviews.contains {
                    $0.identifier == NSOutlineView.disclosureButtonIdentifier && !$0.isHidden
                }
            }
    }
    controller.setNodes([node(1, "", [node(2), node(3, "", [node(4)])])])
    #expect(showsTriangle(2) == false)
    #expect(showsTriangle(3) == true)
    controller.setNodes([node(1, "", [node(2, "", [node(5)]), node(3)])])
    #expect(showsTriangle(2) == true)
    #expect(showsTriangle(3) == false)
}

/// Folders that were out of view when they changed show the right triangle once
/// they are scrolled into view, whether they had been in view before or not.
@MainActor
@Test(arguments: [true, false])
func trianglesOutOfViewFollowToo(isUnlistedAfterwards: Bool) async {
    func nodes(unlisted: Bool) -> [Node] {
        [node(1, "", (100..<400).map {
            Node(id: $0, title: "Folder \($0)", detail: nil, mayHaveChildren: unlisted, children: [])
        })]
    }
    let controller = OutlineTreeController<Int>()
    controller.setNodes(nodes(unlisted: !isUnlistedAfterwards))
    let window = makeWindow(for: controller)
    defer { window.contentView = nil }
    func scroll(to id: Int) {
        controller.outlineView.scrollRowToVisible(controller.row(for: id) ?? 0)
        window.layoutIfNeeded()
        window.displayIfNeeded()
    }
    func showsTriangle(_ id: Int) -> Bool? {
        controller.row(for: id)
            .flatMap { controller.outlineView.rowView(atRow: $0, makeIfNecessary: true) }
            .map { row in
                row.subviews.contains {
                    $0.identifier == NSOutlineView.disclosureButtonIdentifier && !$0.isHidden
                }
            }
    }
    scroll(to: 250)
    #expect(showsTriangle(250) == !isUnlistedAfterwards)
    scroll(to: 100)

    controller.setNodes(nodes(unlisted: isUnlistedAfterwards))
    for id in [100, 250, 399] {
        scroll(to: id)
        #expect(showsTriangle(id) == isUnlistedAfterwards, "Folder \(id)")
    }
}

@MainActor
@Test func removedSelectedFolderIsDeselectedAndOthersStay() {
    let controller = OutlineTreeController<Int>()
    controller.setNodes([node(1, "", [node(2, "", [node(3)]), node(4, "", [node(5)]), node(6)])])
    controller.setExpanded(true, for: 2)
    controller.setExpanded(true, for: 4)
    controller.setSelection([3])
    let lastItem = controller.rowItems.last

    let smaller = [node(1, "", [node(4), node(6)])]
    controller.setNodes(smaller)

    #expect(controller.rowTexts == texts(of: smaller, expanded: [1]))
    #expect(controller.selectedIDs.isEmpty)
    #expect(controller.rowItems.last == lastItem)
}

/// Shows a controller's tree in a window that is never on screen, because
/// AppKit only lays out rows and scrolls in a window.
@MainActor
private func makeWindow(for controller: OutlineTreeController<Int>) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 280),
        styleMask: .borderless,
        backing: .buffered,
        defer: true
    )
    window.contentView = controller.scrollView
    window.layoutIfNeeded()
    return window
}

@MainActor
@Test(arguments: [false, true])
func foldersInViewStayInPlaceWhenOthersAppearAbove(reloads: Bool) {
    let controller = OutlineTreeController<Int>()
    controller.setNodes([node(1, "", (100..<300).map { node($0) })])
    let window = makeWindow(for: controller)
    defer { window.contentView = nil }
    let clipView = controller.scrollView.contentView
    clipView.scroll(to: NSPoint(x: 0, y: 100 * controller.outlineView.rowHeight + 10))
    controller.scrollView.reflectScrolledClipView(clipView)

    /// The first folder in view and how far its top is above the edge.
    func top() -> (id: Int?, offset: CGFloat) {
        let row = controller.outlineView.row(at: NSPoint(x: 5, y: clipView.bounds.minY + 1))
        let item = controller.outlineView.item(atRow: row) as? OutlineNodeBox<Int>
        return (item?.id, clipView.bounds.minY - controller.outlineView.rect(ofRow: row).minY)
    }
    let before = top()
    #expect(before.id == 199)

    // Swapping two folders far below makes the tree reload completely.
    let known = Array(100..<300)
    let rest = reloads ? known.dropLast(2) + [299, 298] : known[...]
    controller.setNodes([node(1, "", (50..<60).map { node($0) } + rest.map { node($0) })])
    window.layoutIfNeeded()

    #expect(top().id == before.id)
    #expect(top().offset == before.offset)
}

@MainActor
@Test func rebuiltTreeSharesWhatDidNotChange() throws {
    func rows(detail: String) -> [OutlineFlatRow<Int>] {
        [(1, nil), (2, 1), (3, 2), (4, 1), (5, 4)].map { id, parentID in
            OutlineFlatRow(id: id, parentID: parentID, title: "\(id)", detail: id == 3 ? OutlineDetail(text: detail, dotColor: .gray) : nil)
        }
    }
    let before = Node.makeTree(from: rows(detail: "Indexing"))
    let after = Node.makeTree(from: rows(detail: "Indexed"), reusing: before)

    #expect(after == Node.makeTree(from: rows(detail: "Indexed")))
    let old = try #require(before.first)
    let new = try #require(after.first)
    #expect(!sharesStorage(old.children, new.children))
    #expect(!sharesStorage(old.children[0].children, new.children[0].children))
    #expect(sharesStorage(old.children[1].children, new.children[1].children))
}

/// Compares the tree with a simple model of it after many random changes.
@MainActor
@Test(arguments: 1...20)
func randomChangesShowTheRightFolders(seed: UInt64) async throws {
    /// A folder that the test can change, unlike a snapshot.
    final class Folder {
        let id: Int
        var detail = "Indexed"
        var children: [Folder] = []
        init(id: Int) { self.id = id }
        var all: [Folder] { [self] + children.flatMap(\.all) }
        var node: Node { ChidoriAppTests.node(id, detail, children.map(\.node)) }
        func rows(parentID: Int? = nil) -> [OutlineFlatRow<Int>] {
            [OutlineFlatRow(id: id, parentID: parentID, title: "Folder \(id)", detail: OutlineDetail(text: detail, dotColor: .gray))]
                + children.flatMap { $0.rows(parentID: id) }
        }
    }
    var random = SplitMix64(seed: seed)
    func number(below limit: Int) -> Int { Int(random.next() % UInt64(limit)) }

    let root = Folder(id: 1)
    var nextID = 2
    var expanded: Set<Int> = [1]
    let controller = OutlineTreeController<Int>()
    var nodes = [root.node]
    controller.setNodes(nodes)

    for _ in 0..<40 {
        // Lets other tests use the main actor in between.
        await Task.yield()
        for _ in 0...number(below: 4) {
            let folders = root.all
            let folder = folders[number(below: folders.count)]
            switch number(below: 10) {
            case 0..<6:
                folder.children.insert(Folder(id: nextID), at: number(below: folder.children.count + 1))
                nextID += 1
            case 6:
                folder.detail = "Stale \(nextID)"
            case 7 where !folder.children.isEmpty:
                let removed = folder.children.remove(at: number(below: folder.children.count))
                expanded.subtract(removed.all.map(\.id))
            case 8:
                folder.children.reverse()
            default:
                break
            }
        }
        // Every other run shares the unchanged parts, as the app does.
        nodes = seed.isMultiple(of: 2)
            ? Node.makeTree(from: root.rows(), reusing: nodes)
            : [root.node]
        controller.setNodes(nodes)
        try #require(controller.rowItemTexts == texts(of: [root.node], expanded: expanded))

        // Expand or collapse a folder that is in view, as a user can.
        let shown = root.all.filter { controller.row(for: $0.id) != nil && !$0.children.isEmpty }
        if !shown.isEmpty {
            let folder = shown[number(below: shown.count)]
            let expands = !expanded.contains(folder.id)
            controller.setExpanded(expands, for: folder.id)
            if expands { expanded.insert(folder.id) } else { expanded.remove(folder.id) }
        }
        try #require(controller.rowItemTexts == texts(of: [root.node], expanded: expanded))
    }
}
