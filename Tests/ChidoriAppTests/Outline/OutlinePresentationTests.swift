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
            folder: Folder(
                id: 1,
                volumeID: 1,
                parentID: nil,
                path: try RelativePath("Library"),
                indexState: .indexed
            ),
            depth: 0
        ),
        LibraryFolderRow(
            folder: Folder(
                id: 2,
                volumeID: 1,
                parentID: 1,
                path: try RelativePath("Library/Photos"),
                indexState: .notIndexed
            ),
            depth: 1
        ),
        LibraryFolderRow(
            folder: Folder(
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

@Test func everyMarkHasItsOwnShapeAndWords() {
    let marks: [FolderMark] = [.notIndexed, .partlyIndexed, .indexing, .indexed]
    let reasons = FolderMark.Reason.allCases.map { FolderMark.needsALook($0) }
    #expect(marks.map(\.text) == ["Not indexed", "Partly indexed", "Indexing", "Indexed"])
    #expect(reasons.map(\.text) == ["Missing", "Couldn't be read", "May have changed"])

    let shapes = Set((marks + reasons).map(\.outlineMark.shape))
    // All reasons share the triangle.
    #expect(shapes.count == marks.count + 1)
    // What waits looks like what is known of it, but says so.
    let waiting = FolderMark.Coverage.allCases.map { FolderMark.waiting($0) }
    #expect(waiting.map(\.outlineMark.shape)
        == [FolderMark.notIndexed, .partlyIndexed, .indexed].map(\.outlineMark.shape))
    #expect(waiting.map(\.text) == [
        "Waiting to be indexed", "Partly indexed, the rest is waiting", "Indexed, waiting to be indexed again",
    ])
    #expect(FolderMark.indexing.outlineMark.shape == .progress)
    for mark in marks + reasons {
        #expect(mark.outlineMark.text == mark.text)
        if case .symbol(let name) = mark.outlineMark.shape {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil)
        }
    }
}

@MainActor
@Test func rowShowsItsMarkAsASymbolAndExplainsItInWords() {
    let cell = OutlineRowCellView(frame: .zero)
    let half = OutlineMark(shape: .symbol("circle.lefthalf.filled"), text: "Partly indexed")
    cell.configure(title: "Photos", mark: half, detail: "Red label")
    #expect(cell.symbolName == "circle.lefthalf.filled")
    #expect(!cell.showsProgress)
    #expect(cell.toolTip == "Partly indexed")
    #expect(cell.detailText == "Red label")
    #expect(cell.accessibilityLabel() == "Photos, Partly indexed, Red label")

    cell.configure(title: "Photos", mark: half, detail: nil, isLoading: true)
    #expect(cell.accessibilityLabel() == "Photos, Partly indexed, loading subfolders")
    #expect(cell.symbolName == "circle.lefthalf.filled")

    // Rows are reused, so nothing of the earlier mark may stay.
    let moving = OutlineMark(shape: .progress, text: "Indexing")
    cell.configure(title: "Trips", mark: moving, detail: nil, reducesMotion: false)
    #expect(cell.showsProgress)
    #expect(cell.symbolName == nil)
    #expect(cell.accessibilityLabel() == "Trips, Indexing")
    cell.configure(title: "Trips", mark: moving, detail: nil, reducesMotion: true)
    #expect(!cell.showsProgress)
    let still = cell.symbolName
    #expect(still != nil)
    #expect(!FolderMark.allShapes.contains(.symbol(still ?? "")))

    cell.configure(title: "Trips", detail: nil)
    #expect(cell.symbolName == nil)
    #expect(!cell.showsProgress)
    #expect(cell.toolTip == nil)
}

/// Also for rows that are in view already.
@MainActor
@Test func turningOnReduceMotionChangesTheRowsInView() {
    let isReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let cell = OutlineRowCellView(frame: .zero)
    // As if the setting had been the other one when the row was made.
    cell.configure(
        title: "Trips",
        mark: OutlineMark(shape: .progress, text: "Indexing"),
        detail: "Red label",
        reducesMotion: !isReduced
    )
    #expect(cell.showsProgress == isReduced)
    NSWorkspace.shared.notificationCenter.post(
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
        object: NSWorkspace.shared
    )
    #expect(cell.showsProgress == !isReduced)
    #expect(cell.detailText == "Red label")
}

private extension FolderMark {
    static var allShapes: Set<OutlineMark.Shape> {
        Set([notIndexed, partlyIndexed, indexed, needsALook(.missing)].map(\.outlineMark.shape))
    }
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
    let mark = OutlineMark(shape: .symbol("circle.lefthalf.filled"), text: "Partly indexed")
    let longName = "2024-08-17 Summer holidays with the whole family"
    let longestLabel = try #require(
        Label.allCases.map(ColorLabelText.outlineDetail).max { $0.text.count < $1.text.count }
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
        let (markFrame, title, dot, label) = (frames[0], frames[1], frames[2], frames[3])
        #expect(markFrame.minX >= 0)
        #expect(markFrame.maxX <= title.minX)
        #expect(title.maxX <= dot.minX)
        // Symbols can have a margin that isn't part of their size.
        let dotView = cell.subviews[2]
        #expect(dotView.alignmentRect(forFrame: dotView.frame).size == CGSize(width: 8, height: 8))
        #expect(dot.maxX <= label.minX)
        #expect(label.maxX <= controller.scrollView.contentSize.width)
        // Color labels are never cut off, and enough of the name stays readable.
        #expect(cell.subviews[3].frame.width >= cell.subviews[3].intrinsicContentSize.width)
        #expect(title.width >= (alwaysShowsScrollBars ? 45 : 60), "\(title.width) points at depth \(row)")
    }
}
