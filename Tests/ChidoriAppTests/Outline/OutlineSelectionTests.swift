// Covers selecting several folders and right-clicks in
// features/browsing/folder-tree.feature.
import AppKit
import Testing
@testable import ChidoriApp

private typealias Node = OutlineNodeSnapshot<Int>

private func node(_ id: Int, _ children: [Node] = []) -> Node {
    Node(id: id, title: "Folder \(id)", detail: nil, children: children)
}

/// 1 has 2 (with 3 and 4 inside), 5 and 6. All are in view.
@MainActor
private struct Tree {
    final class Log {
        var selections: [[Int]] = []
        var actions: [[Int]] = []
    }

    let controller = OutlineTreeController<Int>()
    let log = Log()
    static let nodes = [node(1, [node(2, [node(3), node(4)]), node(5), node(6)])]

    init() {
        controller.setNodes(Self.nodes)
        controller.setExpanded(true, for: 2)
        controller.onSelectionChange = { [log] in log.selections.append($0) }
        controller.menuItems = { [log] ids in
            [
                OutlineMenuItem(title: "Index \(ids)", isEnabled: true) { log.actions.append(ids) },
                OutlineMenuItem(title: "Off", isEnabled: false, help: "Not now") {},
            ]
        }
    }

    func click(_ id: Int, extending: Bool = false) throws {
        let row = try #require(controller.row(for: id))
        controller.outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: extending)
    }

    /// Clicks the triangle of a folder.
    func toggle(_ id: Int) throws {
        let item = controller.outlineView.item(atRow: try #require(controller.row(for: id)))
        if controller.outlineView.isItemExpanded(item) {
            controller.outlineView.collapseItem(item)
        } else {
            controller.outlineView.expandItem(item)
        }
    }
}

/// Such as in the Keyword List, where the keys belong to a field above it.
@MainActor
@Test func aListWithoutTheKeyboardShowsWhichRowTheKeysAreAbout() throws {
    let tree = Tree()
    tree.controller.leavesKeyboard = true
    let window = PretendWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 300), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = tree.controller.scrollView
    defer { window.close() }
    window.layoutIfNeeded()
    func strongRows() throws -> [Int] {
        try [1, 2, 3, 4, 5, 6].filter { id in
            let row = try #require(tree.controller.row(for: id))
            let cell = try #require(tree.controller.outlineView.view(atColumn: 0, row: row, makeIfNecessary: false))
            return (cell as? NSTableCellView)?.backgroundStyle == .emphasized
        }
    }
    #expect(try strongRows() == [])
    for id in [3, 5] {
        tree.controller.setSelection([id])
        #expect(try strongRows() == [id])
    }
    #expect(!tree.controller.outlineView.acceptsFirstResponder)
}

@MainActor
@Test func severalFoldersCanBeSelected() throws {
    let tree = Tree()
    #expect(tree.controller.outlineView.allowsMultipleSelection)
    try tree.click(6)
    try tree.click(3, extending: true)
    #expect(tree.log.selections == [[6], [3, 6]])
    #expect(tree.controller.selectedIDs == [3, 6])

    // The app may also select several, without telling itself.
    tree.controller.syncSelectionFromBinding([2, 5])
    #expect(tree.controller.selectedIDs == [2, 5])
    #expect(tree.log.selections.count == 2)
}

@MainActor
@Test func selectionOfSeveralSurvivesChangesOfTheTree() {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([3, 6])
    tree.controller.setNodes([node(1, [node(0), node(2, [node(3), node(4)]), node(6)])])
    #expect(tree.controller.selectedIDs == [3, 6])
    // Another order reloads everything.
    tree.controller.setNodes([node(1, [node(6), node(2, [node(4), node(3)])])])
    #expect(tree.controller.selectedIDs == [6, 3])
    #expect(tree.log.selections.isEmpty)
}

/// Otherwise the grid would show another folder.
@MainActor
@Test func collapsingAFolderDoesNotChangeWhatIsSelected() throws {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([3, 6])
    try tree.toggle(2)
    #expect(tree.log.selections.isEmpty)
    tree.controller.syncSelectionFromBinding([3, 6])
    #expect(tree.controller.row(for: 3) == nil)

    try tree.toggle(2)
    #expect(tree.controller.selectedIDs == [3, 6])
    #expect(tree.log.selections.isEmpty)
}

@MainActor
@Test func anotherFolderCanBeSelectedWhileTheOpenOneIsHidden() throws {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([3])
    try tree.toggle(2)
    try tree.click(5)
    #expect(tree.log.selections == [[5]])
}

/// The app takes over a click a moment later. Until then the tree must not go
/// back to the folder that was selected before.
@MainActor
@Test func newSelectionStaysWhenAFolderExpandsRightAfterwards() throws {
    let tree = Tree()
    try tree.toggle(2)
    tree.controller.syncSelectionFromBinding([5])
    try tree.click(6)
    try tree.toggle(2)
    #expect(tree.controller.selectedIDs == [6])
}

@MainActor
@Test func selectedFolderIsRevealedOnceItIsKnown() {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([7])
    #expect(tree.controller.selectedIDs.isEmpty)
    tree.controller.setNodes([node(1, [node(2, [node(3), node(4)]), node(5, [node(7)]), node(6)])])
    tree.controller.syncSelectionFromBinding([7])
    #expect(tree.controller.isExpanded(5))
    #expect(tree.controller.selectedIDs == [7])
}

@MainActor
@Test func clickOnEmptySpaceKeepsTheSelection() {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([5])
    tree.controller.outlineView.deselectAll(nil)
    #expect(tree.controller.selectedIDs == [5])
    #expect(tree.log.selections.isEmpty)
}

@MainActor
@Test func rightClickIsAboutTheClickedRowOrTheWholeSelection() throws {
    let tree = Tree()
    tree.controller.syncSelectionFromBinding([5, 6])
    func menu(on id: Int) throws -> NSMenu {
        tree.controller.menu(forClickedRow: try #require(tree.controller.row(for: id)))
    }
    #expect(try menu(on: 3).items.map(\.title) == ["Index [3]", "Off"])
    #expect(try menu(on: 6).items.map(\.title) == ["Index [5, 6]", "Off"])
    #expect(try menu(on: 6).items.map(\.isEnabled) == [true, false])
    #expect(try menu(on: 6).items.map(\.toolTip) == [nil, "Not now"])
    #expect(tree.controller.selectedIDs == [5, 6])

    let chosen = try menu(on: 3)
    try #require(!chosen.items.isEmpty)
    chosen.performActionForItem(at: 0)
    #expect(tree.log.actions == [[3]])
    #expect(tree.log.selections.isEmpty)

    // AppKit asks the delegate right before a menu opens, and then updates which
    // items are enabled. Without a clicked row it is about the selection.
    let real = try #require(tree.controller.outlineView.menu)
    real.delegate?.menuNeedsUpdate?(real)
    real.update()
    #expect(real.items.map(\.title) == ["Index [5, 6]", "Off"])
    #expect(real.items.map(\.isEnabled) == [true, false])
}
