// Scenarios: "Marks are explained in words", "A problem stands out, and the names stay in
// place", "Rows fit the sidebar" and "The tree says where indexing is without moving" in
// features/browsing/folder-tree.feature.
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func flatRowsBuildOrderedOutlineTreeWithAccessibilityLabels() {
    let rows = [
        OutlineFlatRow(id: 1, parentID: nil as Int?, title: "Library", detail: nil),
        OutlineFlatRow(id: 2, parentID: 1, title: "Photos", detail: "Indexed"),
        OutlineFlatRow(id: 2, parentID: 1, title: "Duplicate", detail: "Ignored"),
        OutlineFlatRow(id: 3, parentID: 2, title: "2024", detail: "Not indexed"),
        OutlineFlatRow(id: 4, parentID: 1, title: "Zebras", detail: "Stale"),
    ]
    let nodes = OutlineNodeSnapshot<Int>.makeTree(from: rows)
    #expect(nodes.count == 1)
    let root = nodes[0]
    #expect(root.id == 1)
    #expect(root.title == "Library")
    #expect(root.accessibilityLabel == "Library")
    #expect(root.children.map(\.id) == [2, 4])
    #expect(root.children[0].children.map(\.id) == [3])
    #expect(root.children[0].accessibilityLabel == "Photos, Indexed")
    #expect(root.children[0].children[0].accessibilityLabel == "2024, Not indexed")

    let cyclic = OutlineNodeSnapshot<Int>.makeTree(from: [
        OutlineFlatRow(id: 1, parentID: 2, title: "A", detail: nil),
        OutlineFlatRow(id: 2, parentID: 1, title: "B", detail: nil),
        OutlineFlatRow(id: 3, parentID: 1, title: "Attached descendant", detail: nil),
    ])
    #expect(cyclic.isEmpty)
    let selfParent = OutlineNodeSnapshot<Int>.makeTree(from: [
        OutlineFlatRow(id: 1, parentID: 1, title: "Self", detail: nil),
    ])
    #expect(selfParent.isEmpty)
    let orphanChain = OutlineNodeSnapshot<Int>.makeTree(from: [
        OutlineFlatRow(id: 5, parentID: 99, title: "Orphan", detail: nil),
        OutlineFlatRow(id: 6, parentID: 5, title: "Child", detail: nil),
    ])
    #expect(orphanChain.map(\.id) == [5])
    #expect(orphanChain[0].children.map(\.id) == [6])
}

@Test func folderRowsConvertToOutlineNodesWithStateDetails() throws {
    let rows = [
        LibraryFolderRow(
            folder: try Folder(
                id: 1,
                volumeID: 1,
                parentID: nil,
                path: try RelativePath("Library"),
                indexState: .indexed,
                lastCheckedAt: 5
            ),
            depth: 0
        ),
        LibraryFolderRow(
            folder: try Folder(
                id: 2,
                volumeID: 1,
                parentID: 1,
                path: try RelativePath("Library/Photos"),
                indexState: .notIndexed
            ),
            depth: 1
        ),
        LibraryFolderRow(
            folder: try Folder(
                id: 3,
                volumeID: 1,
                parentID: 2,
                path: try RelativePath("Library/Photos/2024"),
                indexState: .stale,
                lastCheckedAt: 1
            ),
            depth: 2
        ),
    ]
    let nodes = FolderList(rows: rows).nodes
    #expect(nodes.count == 1)
    #expect(nodes[0].id == 1)
    #expect(nodes[0].mark?.text == "Partly indexed")
    #expect(nodes[0].children.map(\.id) == [2])
    #expect(nodes[0].children[0].title == "Photos")
    #expect(nodes[0].children[0].mark?.text == "Partly indexed")
    #expect(nodes[0].children[0].children[0].id == 3)
    #expect(nodes[0].children[0].children[0].mark?.text == "May have changed")
}

@MainActor
@Test func outlineControllerExpandsRootAndPreservesExpansionAndSelectionAcrossReload() throws {
    let nodes = [
        OutlineNodeSnapshot<Int>(
            id: 1,
            title: "Library",
            detail: "Indexed",
            children: [
                OutlineNodeSnapshot<Int>(
                    id: 2,
                    title: "Photos",
                    detail: "Indexed",
                    children: [
                        OutlineNodeSnapshot<Int>(id: 3, title: "2024", detail: "Not indexed", children: []),
                    ]
                ),
                OutlineNodeSnapshot<Int>(id: 4, title: "Zebras", detail: "Stale", children: []),
            ]
        ),
    ]
    let controller = OutlineTreeController<Int>()
    var selected: Int?
    var selectionCallbacks = 0
    controller.onSelectionChange = { ids in
        selected = ids.first
        selectionCallbacks += 1
    }
    controller.setNodes(nodes)
    #expect(controller.visibleRowCount == 3)
    #expect(controller.isExpanded(1))
    #expect(!controller.isExpanded(2))

    controller.syncSelectionFromBinding([])
    controller.setExpanded(true, for: 2)
    #expect(controller.isExpanded(2))
    #expect(controller.visibleRowCount == 4)
    let row = try #require(controller.row(for: 3))
    controller.outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    #expect(selected == 3)
    #expect(selectionCallbacks == 1)
    #expect(controller.selectedIDs == [3])
    controller.syncSelectionFromBinding([3])

    let refreshed = [
        OutlineNodeSnapshot<Int>(
            id: 1,
            title: "Library",
            detail: "Indexed",
            children: [
                OutlineNodeSnapshot<Int>(
                    id: 2,
                    title: "Photos",
                    detail: "Indexed",
                    children: [
                        OutlineNodeSnapshot<Int>(id: 3, title: "2024", detail: "Indexed", children: []),
                    ]
                ),
                OutlineNodeSnapshot<Int>(id: 4, title: "Zebras", detail: "Stale", children: []),
            ]
        ),
    ]
    controller.setNodes(refreshed)
    #expect(controller.isExpanded(1))
    #expect(controller.isExpanded(2))
    #expect(controller.selectedIDs == [3])
    #expect(controller.visibleRowCount == 4)
    #expect(controller.row(for: 3) == 2)

    // A user collapse deselects the hidden row; an unchanged binding value
    // must not reopen the branch on the next SwiftUI update.
    controller.setExpanded(false, for: 2)
    #expect(controller.visibleRowCount == 3)
    #expect(controller.selectedIDs.isEmpty)
    controller.syncSelectionFromBinding([3])
    #expect(!controller.isExpanded(2))
    #expect(controller.visibleRowCount == 3)
    #expect(controller.selectedIDs.isEmpty)

    // Re-expanding the collapsed branch restores the bound selection highlight.
    controller.setExpanded(true, for: 2)
    #expect(controller.selectedIDs == [3])
    controller.setExpanded(false, for: 2)
    #expect(controller.selectedIDs.isEmpty)

    // A user disclosure toggle goes through NSOutlineView directly and must
    // restore the highlight too, not only the programmatic setExpanded helper.
    let item2Row = try #require(controller.row(for: 2))
    let item2 = try #require(controller.outlineView.item(atRow: item2Row))
    controller.outlineView.expandItem(item2)
    #expect(controller.selectedIDs == [3])
    controller.outlineView.collapseItem(item2)
    #expect(controller.selectedIDs.isEmpty)
    controller.outlineView.expandItem(item2)
    #expect(controller.selectedIDs == [3])
    controller.outlineView.collapseItem(item2)

    // A genuine binding change still selects and reveals the new folder.
    controller.syncSelectionFromBinding([4])
    #expect(controller.selectedIDs == [4])
    #expect(controller.visibleRowCount == 3)
    controller.setSelection([999])
    #expect(controller.selectedIDs.isEmpty)
    controller.setSelection([3])
    #expect(controller.selectedIDs == [3])
    #expect(controller.isExpanded(2))
}

@MainActor
@Test func outlineControllerAppliesPendingBindingSelectionWhenNodeAppears() {
    let leafRoot = [
        OutlineNodeSnapshot<Int>(id: 1, title: "Library", detail: "Not indexed", children: []),
    ]
    let populated = [
        OutlineNodeSnapshot<Int>(
            id: 1,
            title: "Library",
            detail: "Indexing",
            children: [
                OutlineNodeSnapshot<Int>(id: 2, title: "Photos", detail: "Indexing", children: []),
            ]
        ),
    ]
    let controller = OutlineTreeController<Int>()
    controller.setNodes(leafRoot)
    controller.syncSelectionFromBinding([2])
    #expect(controller.selectedIDs.isEmpty)
    controller.setNodes(populated)
    controller.syncSelectionFromBinding([2])
    #expect(controller.selectedIDs == [2])
    #expect(controller.isExpanded(1))

    let initiallyEmpty = OutlineTreeController<Int>()
    initiallyEmpty.setNodes([])
    initiallyEmpty.syncSelectionFromBinding([2])
    initiallyEmpty.setNodes(populated)
    initiallyEmpty.syncSelectionFromBinding([2])
    #expect(initiallyEmpty.selectedIDs == [2])
}

@MainActor
@Test func outlineControllerExpandsDiscoveredChildrenAfterLeafOrEmptyLoad() throws {
    let leafRoot = [
        OutlineNodeSnapshot<Int>(id: 1, title: "Library", detail: "Not indexed", children: []),
    ]
    let populated = [
        OutlineNodeSnapshot<Int>(
            id: 1,
            title: "Library",
            detail: "Indexing",
            children: [
                OutlineNodeSnapshot<Int>(id: 2, title: "Photos", detail: "Indexing", children: []),
            ]
        ),
    ]

    let controller = OutlineTreeController<Int>()
    controller.setNodes(leafRoot)
    #expect(controller.visibleRowCount == 1)
    controller.setNodes(populated)
    #expect(controller.isExpanded(1))
    #expect(controller.visibleRowCount == 2)
    #expect(controller.row(for: 2) == 1)

    let initiallyEmpty = OutlineTreeController<Int>()
    initiallyEmpty.setNodes([])
    initiallyEmpty.setNodes(populated)
    #expect(initiallyEmpty.isExpanded(1))
    #expect(initiallyEmpty.visibleRowCount == 2)
    #expect(initiallyEmpty.row(for: 2) == 1)
}

@MainActor
@Test func outlineCellShowsTitleDetailAndAccessibilityLabel() {
    let cell = OutlineRowCellView(frame: .zero)
    cell.configure(title: "Photos", detail: "Not indexed")
    #expect(cell.accessibilityLabel() == "Photos, Not indexed")
    #expect(cell.titleText == "Photos")
    #expect(cell.detailText == "Not indexed")
    cell.configure(title: "Photos", detail: nil)
    #expect(cell.accessibilityLabel() == "Photos")
    #expect(cell.detailText == nil)
    cell.configure(title: "Photos", detail: "")
    #expect(cell.accessibilityLabel() == "Photos")
    #expect(cell.detailText == nil)
}

/// What a row shows for this mark.
@MainActor
private func symbolName(of mark: FolderMark) -> String? {
    let cell = OutlineRowCellView(frame: .zero)
    cell.configure(title: "Photos", mark: mark.outlineMark, detail: nil)
    return cell.symbolName
}

@MainActor
@Test func everyMarkHasItsOwnSymbolAndWords() throws {
    let marks: [FolderMark] = [.notIndexed, .partlyIndexed, .indexing, .indexed]
    let reasons = FolderMark.Reason.allCases.map { FolderMark.needsALook($0) }
    #expect(marks.map(\.text) == ["Not indexed", "Partly indexed", "Indexing", "Indexed"])
    #expect(reasons.map(\.text) == ["Missing", "Couldn't be read", "May have changed"])

    // Nothing is left to do in an indexed folder, so its row only says it in words.
    #expect(symbolName(of: .indexed) == nil)
    // A missing folder and one that couldn't be read share the triangle. One that may have
    // changed isn't a problem.
    #expect(symbolName(of: .needsALook(.missing)) == "exclamationmark.triangle")
    #expect(symbolName(of: .needsALook(.unreadable)) == "exclamationmark.triangle")
    #expect(Set((marks + reasons).map(symbolName)).count == marks.count + 2)
    // What waits looks like what is known of it, but says so.
    let waiting = FolderMark.Coverage.allCases.map { FolderMark.waiting($0) }
    #expect(waiting.map(symbolName) == [FolderMark.notIndexed, .partlyIndexed, .indexed].map(symbolName))
    #expect(waiting.map(\.text) == [
        "Waiting to be indexed", "Partly indexed, the rest is waiting", "Indexed, waiting to be indexed again",
    ])
    for mark in marks + reasons {
        #expect(mark.outlineMark.text == mark.text)
    }
    for mark in marks + reasons where mark != .indexed {
        let name = try #require(symbolName(of: mark), "\(mark.text)")
        #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil)
    }
}

@MainActor
@Test func rowShowsItsMarkAsASymbolAndExplainsItInWords() {
    let cell = OutlineRowCellView(frame: .zero)
    let half = FolderMark.partlyIndexed.outlineMark
    cell.configure(title: "Photos", mark: half, detail: "Red label")
    #expect(cell.symbolName == "circle.lefthalf.filled")
    #expect(cell.toolTip == "Photos\nPartly indexed")
    #expect(cell.detailText == "Red label")
    #expect(cell.accessibilityLabel() == "Photos, Partly indexed, Red label")

    cell.configure(title: "Photos", mark: half, detail: nil, isLoading: true)
    #expect(cell.accessibilityLabel() == "Photos, Partly indexed, loading subfolders")
    #expect(cell.symbolName == "circle.lefthalf.filled")

    // Rows are reused, so nothing of the earlier mark may stay.
    cell.configure(title: "Trips", mark: FolderMark.indexing.outlineMark, detail: nil)
    #expect(cell.symbolName == "arrow.triangle.2.circlepath")
    #expect(!cell.subviews.contains { $0 is NSProgressIndicator }, "nothing in the tree moves")
    #expect(cell.toolTip == "Trips\nIndexing")
    #expect(cell.accessibilityLabel() == "Trips, Indexing")

    cell.configure(title: "Trips", mark: FolderMark.indexed.outlineMark, detail: nil)
    #expect(cell.symbolName == nil)
    #expect(cell.toolTip == "Trips\nIndexed")
    #expect(cell.accessibilityLabel() == "Trips, Indexed")

    cell.configure(title: "Trips", detail: nil)
    #expect(cell.symbolName == nil)
    #expect(cell.toolTip == "Trips")
}

/// The pictures that a row shows: the folder before the name, and the mark after it if there
/// is one.
@MainActor
private func pictures(in cell: OutlineRowCellView) -> [NSImageView] {
    cell.layoutSubtreeIfNeeded()
    return cell.subviews
        .compactMap { $0 as? NSImageView }
        .filter { !$0.isHidden && $0.image != nil }
        .sorted { $0.frame.minX < $1.frame.minX }
}

@MainActor
@Test func theNameStaysInPlaceAndTheMarkIsBehindIt() throws {
    let cell = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    let title = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
    let name = String(repeating: "long name ", count: 10)
    cell.configure(title: name, mark: FolderMark.indexed.outlineMark, detail: nil)
    let folder = try #require(pictures(in: cell).first)
    #expect(pictures(in: cell).count == 1, "only the folder")
    #expect(folder.frame.maxX <= title.frame.minX)
    let (start, end) = (title.frame.minX, title.frame.maxX)

    for mark in [FolderMark.notIndexed, .partlyIndexed, .indexing, .needsALook(.mayHaveChanged), .needsALook(.missing)] {
        cell.configure(title: name, mark: mark.outlineMark, detail: nil)
        let shown = pictures(in: cell)
        try #require(shown.count == 2, "\(mark.text)")
        #expect(shown[0] === folder)
        #expect(title.frame.minX == start, "\(mark.text)")
        #expect(title.frame.maxX <= shown[1].frame.minX)
        #expect(shown[1].frame.maxX <= cell.bounds.maxX)
    }
    // A name gets the room back once the folder is done.
    cell.configure(title: name, mark: FolderMark.indexed.outlineMark, detail: nil)
    #expect(pictures(in: cell).count == 1)
    #expect(title.frame.maxX == end)
}

/// The colors of macOS adapt to light and dark, so comparing them is enough.
@MainActor
@Test func onlyAProblemIsAsDarkAsTheNames() throws {
    let cell = OutlineRowCellView(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    func color(of mark: FolderMark) throws -> NSColor? {
        cell.configure(title: "Trips", mark: mark.outlineMark, detail: nil)
        return try #require(pictures(in: cell).last).contentTintColor
    }
    #expect(try color(of: .needsALook(.missing)) == .labelColor)
    #expect(try color(of: .needsALook(.unreadable)) == .labelColor)
    #expect(try color(of: .needsALook(.mayHaveChanged)) == nil)
    #expect(try color(of: .notIndexed) == nil)

    // A selected row with the keyboard has a strong color behind it.
    cell.backgroundStyle = .emphasized
    #expect(try color(of: .needsALook(.missing)) == .alternateSelectedControlTextColor)
    cell.backgroundStyle = .normal
    #expect(try #require(pictures(in: cell).last).contentTintColor == .labelColor)
}

@MainActor
@Test func deepOutlineTreesAllowHorizontalScrollingToReachTitles() {
    final class Node {
        let children: [Node]
        init(_ children: [Node]) { self.children = children }
    }
    var node = Node([])
    for _ in 0..<20 {
        node = Node([node])
    }
    func snapshot(_ node: Node, id: inout Int) -> OutlineNodeSnapshot<Int> {
        id += 1
        let currentID = id
        return OutlineNodeSnapshot(
            id: currentID,
            title: "Folder \(currentID)",
            detail: "Not indexed",
            children: node.children.map { snapshot($0, id: &id) }
        )
    }
    var nextID = 0
    let deep = snapshot(node, id: &nextID)
    let controller = OutlineTreeController<Int>()
    #expect(controller.scrollView.hasHorizontalScroller)
    controller.setNodes([deep])
    // Collapsed, none of the deep rows needs any room yet.
    #expect((controller.outlineView.tableColumns.first?.width ?? 0) < 220 + 20 * 12)
    for id in 1...20 {
        controller.setExpanded(true, for: id)
    }
    let deepColumnWidth = controller.outlineView.tableColumns.first?.width ?? 0
    #expect(deepColumnWidth >= 220 + 20 * 12)
    #expect(controller.outlineView.frame.width >= deepColumnWidth + 16)

    let shallow = OutlineTreeController<Int>()
    shallow.setNodes([OutlineNodeSnapshot<Int>(id: 1, title: "Root", detail: nil, children: [])])
    let shallowColumnWidth = shallow.outlineView.tableColumns.first?.width ?? 0
    #expect(shallowColumnWidth < deepColumnWidth)
    #expect(shallow.outlineView.frame.width >= shallowColumnWidth + 16)
}

/// The sidebar is 260 points wide when it opens (#191).
/// macOS shows scroll bars over the rows, or always and next to them, for example
/// while a mouse is connected. Then names get a little less room.
@MainActor
@Test(arguments: [false, true])
func rowsFitTheFolderPaneWithMarkLongNameAndColorLabel(alwaysShowsScrollBars: Bool) throws {
    let mark = OutlineMark(symbolName: "circle.lefthalf.filled", text: "Partly indexed")
    let longName = "2024-08-17 Summer holidays with the whole family"
    let longestLabel = try #require(
        Label.allCases.map(ColorLabelText.colors.outlineDetail).max { $0.text.count < $1.text.count }
    )
    // The root folder and six levels inside it, such as year, month, event.
    var nodes: [OutlineNodeSnapshot<Int>] = []
    for depth in (0...6).reversed() {
        nodes = [OutlineNodeSnapshot(id: depth, title: longName, mark: mark, detail: longestLabel, children: nodes)]
    }
    // Enough rows for a scroll bar, and a collapsed folder with others much deeper
    // inside.
    var deep: [OutlineNodeSnapshot<Int>] = []
    for id in (100...112).reversed() {
        deep = [OutlineNodeSnapshot(id: id, title: longName, detail: nil, children: deep)]
    }
    nodes += deep + (200...240).map {
        OutlineNodeSnapshot(id: $0, title: longName, detail: nil, children: [])
    }
    let controller = OutlineTreeController<Int>()
    controller.scrollView.scrollerStyle = alwaysShowsScrollBars ? .legacy : .overlay
    controller.scrollView.frame = NSRect(x: 0, y: 0, width: 260, height: 400)
    controller.setNodes(nodes)
    for depth in 0...6 {
        controller.setExpanded(true, for: depth)
    }
    controller.scrollView.layoutSubtreeIfNeeded()

    let outline = controller.outlineView
    #expect((controller.scrollView.contentSize.width < 260) == alwaysShowsScrollBars)
    #expect(outline.frame.width <= controller.scrollView.contentSize.width)
    for row in 0...6 {
        let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? OutlineRowCellView)
        cell.layoutSubtreeIfNeeded()
        // Where the parts of the row are in the pane.
        let frames = cell.subviews.map { $0.convert($0.bounds, to: controller.scrollView) }
        // The last one is for the number, which these rows don't have.
        try #require(frames.count == 6)
        let (folder, title, markFrame, dot, label) = (frames[0], frames[1], frames[2], frames[3], frames[4])
        #expect(folder.minX >= 0)
        #expect(folder.maxX <= title.minX)
        #expect(title.maxX <= markFrame.minX)
        #expect(markFrame.maxX < dot.minX, "a gap keeps a triangle apart from the dot")
        // Symbols can have a margin that isn't part of their size.
        let dotView = cell.subviews[3]
        #expect(dotView.alignmentRect(forFrame: dotView.frame).size == CGSize(width: 8, height: 8))
        #expect(dot.maxX <= label.minX)
        #expect(label.maxX <= controller.scrollView.contentSize.width)
        // Color labels are never cut off, and enough of the name stays readable.
        #expect(cell.subviews[4].frame.width >= cell.subviews[4].intrinsicContentSize.width)
        #expect(title.width >= (alwaysShowsScrollBars ? 45 : 60), "\(title.width) points at depth \(row)")
    }
}
