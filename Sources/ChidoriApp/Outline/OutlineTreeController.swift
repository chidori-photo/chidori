import AppKit
import SwiftUI

/// Owns an `NSOutlineView` and maps stable-ID snapshots to its data source.
///
/// Keeping this controller outside the SwiftUI wrapper makes expansion,
/// selection and cell behavior testable without rendering a window.
@MainActor
final class OutlineTreeController<ID: Hashable & Sendable>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private let outlineScrollView = OutlineScrollView()
    private let clipView = OutlineClipView()
    private let list = OutlineListView()
    var outlineView: NSOutlineView { list }

    var scrollView: NSScrollView {
        outlineScrollView
    }

    /// Gets the selected nodes from top to bottom.
    var onSelectionChange: (([ID]) -> Void)?
    /// Gets a selected node that the user clicked or pressed Return on. That changes no
    /// selection, so `onSelectionChange` doesn't.
    var onChoose: ((ID) -> Void)?
    /// The same for Return alone, if it does something else.
    var onReturn: ((ID) -> Void)?
    /// Gets a node that the user double-clicked, after `onChoose`.
    var onDoubleClick: ((ID) -> Void)?
    /// What the Escape key does, if anything.
    var onEscape: (() -> Void)? {
        didSet { list.onEscape = onEscape }
    }
    /// What ⌘⌫ does, if anything. The menu bar can have this key too, but may learn later than the
    /// list who has the keyboard.
    var onCommandDelete: (() -> Void)? {
        didSet { list.onCommandDelete = onCommandDelete }
    }
    /// Tells when the list gets the keyboard, and when it loses it.
    var onKeyboard: ((Bool) -> Void)? {
        didSet { list.onKeyboard = onKeyboard }
    }
    /// Whether the list gets the keyboard as soon as it is in a window.
    var takesKeyboard = false {
        didSet { list.takesKeyboard = takesKeyboard }
    }
    /// The menu for the nodes that the user right-clicked.
    var menuItems: (([ID]) -> [OutlineMenuItem])?
    /// What VoiceOver and the tooltip say for a number, such as "12 photos and videos".
    var spokenCount: (Int) -> String = { $0.formatted() }
    /// Finds the children of a node that the user expanded. Returns false if that
    /// failed, so that the user can expand the node again.
    var onExpand: ((ID) async -> Bool)?
    /// Whether only nodes with children have a triangle, because nobody looks for more in this list.
    var expandsOnlyKnown = false

    private let outlineColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
    private var rootBoxes: [OutlineNodeBox<ID>] = []
    private var boxesByID: [ID: OutlineNodeBox<ID>] = [:]
    /// Which nodes are expanded, and what else a new view for the same tree has to know. Set it before
    /// the first nodes. `outlineViewItemDidExpand` and `outlineViewItemDidCollapse` keep it current,
    /// because asking AppKit about tens of thousands of rows on every update is slow.
    var memory = OutlineMemory<ID>()
    /// The ones among them that AppKit doesn't know about, after a reload or
    /// because they have no children. They expand as soon as they can. AppKit
    /// itself takes care of all others inside a node that is collapsed.
    private var awaitingExpansionIDs = Set<ID>()
    private var isExpandingAwaiting = false
    /// Running calls of `onExpand`. Each stays until it ends, also if the user
    /// collapses the node meanwhile, so that expanding it again doesn't start a
    /// second one.
    private var loadingTasks: [ID: Task<Void, Never>] = [:]
    /// The nodes the user expanded since the main thread was last idle.
    private var justExpandedIDs = Set<ID>()
    private var lastNodes: [OutlineNodeSnapshot<ID>] = []
    /// See `setReplacedMarks`.
    private var replacedMarks: [ID: OutlineMark] = [:]
    /// See `setReplacedDetails`.
    private var replacedDetails: [OutlineDetail: OutlineDetail] = [:]
    /// See `setCounts`.
    private var counts: [ID: Int]?
    /// What the longest name of each level needs, with what stands at the end of its row. Only rows
    /// count that have one: what is inside a collapsed node doesn't.
    private var longestNames: [CGFloat] = []
    /// Whether `longestNames` is out of date. The next layout brings it up to date, once for all changes
    /// since the last one, and not while the user drags the edge of the list.
    private var needsMeasuring = false
    /// Whether rows are gone, so that the names may need less than before. A mark or a number that is
    /// gone isn't enough: a list that is scrolled to its end would move.
    private var mayNeedLess = false
    private var hasAppliedInitialNodes = false
    /// A node to scroll to as soon as the view has a height.
    private var awaitingScrollID: ID?
    /// Where the list began when it was laid out last, or nil before it had a height.
    private var laidOutStart: CGFloat?
    /// Where the upper edge was then, from the lower edge of the window, and how high the window was.
    private var laidOutPlace: (top: CGFloat, windowHeight: CGFloat)?
    /// A node that stays in view as the selected ones do, such as the open one while another is selected.
    var openID: ID?
    /// The selection of the SwiftUI binding, or nil if the tree doesn't show any of
    /// it yet.
    private var syncedSelection: [ID]?
    private var isApplyingState = false
    /// Lets the user drag nodes into others, if there is any.
    var dragging: OutlineDragging<ID>?
    /// The node of this tree that is being dragged, if any. The pasteboard only says that there is one,
    /// because nothing but this tree can do anything with it.
    private var draggedID: ID?
    private static var draggedNode: NSPasteboard.PasteboardType { .init("org.chidori.outline-node") }
    /// A name counts only up to this width, about 90 letters, so that a single one can't make the list endless.
    private static var longestName: CGFloat { 600 }

    override init() {
        super.init()
        configureViews()
    }

    private func configureViews() {
        outlineColumn.resizingMask = .autoresizingMask
        outlineColumn.width = 260
        outlineView.addTableColumn(outlineColumn)
        outlineView.outlineTableColumn = outlineColumn
        outlineView.headerView = nil
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.rowHeight = OutlinePresentationMetrics.rowHeight
        outlineView.indentationPerLevel = OutlinePresentationMetrics.indentationPerLevel
        outlineView.columnAutoresizingStyle = .noColumnAutoresizing
        // The look of a sidebar, with rounded selections and an inset.
        outlineView.style = .sourceList
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.autosaveExpandedItems = false
        outlineView.backgroundColor = .clear
        outlineView.usesAlternatingRowBackgroundColors = false
        let menu = NSMenu()
        // Asks `menuNeedsUpdate` for its items right before it opens.
        menu.delegate = self
        outlineView.menu = menu
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(choose)
        list.onReturn = { [weak self] in
            guard let self, let action = onReturn ?? onChoose else { return false }
            if let id = selectedIDs.first, selectedIDs.count == 1 { action(id) }
            return true
        }
        list.onKeyRow = { [weak self] in self?.showName(ofRow: $0) }
        outlineView.doubleAction = #selector(doubleClick)
        outlineView.registerForDraggedTypes([Self.draggedNode])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)

        clipView.contentHeight = { [weak self] in self?.rowsHeight ?? 0 }
        outlineScrollView.contentView = clipView
        outlineScrollView.documentView = outlineView
        outlineScrollView.hasVerticalScroller = true
        outlineScrollView.autohidesScrollers = true
        outlineScrollView.drawsBackground = false
        outlineScrollView.borderType = .noBorder
        outlineScrollView.onLayout = { [weak self] in
            self?.fitWidth()
            self?.keepRowsOnScreen()
            self?.keepAtStart()
        }
        // AppKit tells this at once, whatever has scrolled, so all of it is drawn together.
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clipView)
    }

    @objc private func boundsChanged() {
        if clipView.bounds.minX != list.sideways {
            placeNames()
        }
    }

    /// Puts a heading above the first row. It scrolls with the rows, so it never covers one, and
    /// the rows can still go on under the window's toolbar.
    ///
    /// The clip view is what scrolls: all views in it move together. It counts from the first row,
    /// so what is above that has a negative place.
    func setHeading(_ view: NSHostingView<some View>) {
        // SwiftUI would keep its text out from under the toolbar.
        view.safeAreaRegions = []
        view.frame = NSRect(
            x: 0, y: -SectionHeadingMetrics.height, width: clipView.bounds.width, height: SectionHeadingMetrics.height)
        view.autoresizingMask = .width
        clipView.addSubview(view)
        clipView.headingHeight = view.frame.height
        outlineScrollView.heading = view
    }

    @objc private func choose() {
        let ids = selectedIDs
        // A click on empty space or on a triangle is about no row that is selected.
        let clicked = (outlineView.item(atRow: outlineView.clickedRow) as? OutlineNodeBox<ID>)?.id
        if let id = ids.first, ids.count == 1, clicked == nil || clicked == id {
            onChoose?(id)
        }
    }

    @objc private func doubleClick() {
        if let box = outlineView.item(atRow: outlineView.clickedRow) as? OutlineNodeBox<ID> {
            onDoubleClick?(box.id)
        }
    }

    /// Gives the list the width of the view, all rows the same indentation, and the names as much room to
    /// scroll sideways as the longest one needs.
    private func fitWidth() {
        measureNames()
        let viewport = outlineScrollView.contentSize.width
        // NSOutlineView extends its cell views 16 pt past the column width, and
        // a sidebar draws the selection 10 pt narrower than the row on each side.
        // Without room for both, a right-aligned detail would stand outside the
        // selection.
        let columnWidth = max(0, viewport - 16 - OutlineListView.margin)
        if abs(outlineColumn.width - columnWidth) > 0.5 {
            outlineColumn.width = columnWidth
        }
        if abs(list.frame.width - viewport) > 0.5 {
            list.setFrameSize(NSSize(width: viewport, height: list.frame.height))
        }
        var width: CGFloat = 0
        if list.numberOfRows > 0 {
            let besideNames = list.start(ofRow: 0) + OutlineRowCellView.spaceBesideName + OutlineListView.margin
            let step = OutlineIndentation.step(
                width: viewport - besideNames, depth: longestNames.count - 1, roomAtEnd: usualRoomAtEnd)
            if list.indentationPerLevel != step {
                list.indentationPerLevel = step
            }
            for (level, name) in longestNames.enumerated() {
                width = max(width, (besideNames + CGFloat(level) * step + name).rounded(.up))
            }
        }
        // Only if there is something to see, or a Mac that always shows scroll bars would have one here
        // for nothing.
        let scrolls = width > viewport
        if outlineScrollView.hasHorizontalScroller != scrolls {
            outlineScrollView.hasHorizontalScroller = scrolls
            outlineScrollView.invalidateIntrinsicContentSize()
        }
        if clipView.contentWidth != width {
            clipView.contentWidth = width
            scrollSideways(to: clipView.bounds.minX)
            outlineScrollView.reflectScrolledClipView(clipView)
        }
        placeNames()
    }

    /// What the end of a row usually needs. Always the same for a list, so that no number and no mark
    /// changes the indentation.
    private var usualRoomAtEnd: CGFloat {
        OutlinePresentationMetrics.roomAtEnd(hasMark: true, hasDot: counts == nil, count: counts == nil ? nil : 1_000)
    }

    private func measureNames() {
        guard needsMeasuring else {
            return
        }
        needsMeasuring = false
        var longest: [CGFloat] = []
        measure(rootBoxes, level: 0, into: &longest)
        if !mayNeedLess {
            for (level, name) in longestNames.enumerated() where longest.indices.contains(level) {
                longest[level] = max(longest[level], name)
            }
        }
        mayNeedLess = false
        longestNames = longest
    }

    private func measure(_ boxes: [OutlineNodeBox<ID>], level: Int, into longest: inout [CGFloat]) {
        if longest.count == level {
            longest.append(0)
        }
        for box in boxes {
            let name = box.nameWidth ?? NameWidth.of(box.title)
            box.nameWidth = name
            let atEnd = OutlinePresentationMetrics.roomAtEnd(
                hasMark: (replacedMarks[box.id] ?? box.mark)?.symbolName != nil, hasDot: box.detail != nil,
                count: counts?[box.id])
            longest[level] = max(longest[level], min(name, Self.longestName) + atEnd)
            // Our own set first, because asking AppKit takes longer.
            if !box.children.isEmpty, memory.expandedIDs.contains(box.id), list.isItemExpanded(box) {
                measure(box.children, level: level + 1, into: &longest)
            }
        }
    }

    /// Has the next layout look for the longest names again.
    private func namesChanged() {
        needsMeasuring = true
        outlineScrollView.needsLayout = true
    }

    /// Puts the names and triangles where they are scrolled to, and the list and its heading back into view.
    private func placeNames() {
        list.sideways = clipView.bounds.minX
        for view in [list, outlineScrollView.heading].compactMap(\.self) where view.frame.minX != list.sideways {
            view.setFrameOrigin(NSPoint(x: list.sideways, y: view.frame.minY))
        }
        list.enumerateAvailableRowViews { rowView, row in
            self.placeName(in: rowView, row: row)
        }
    }

    private func placeName(in rowView: NSTableRowView, row: Int) {
        guard row >= 0, rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? OutlineRowCellView else {
            return
        }
        cell.frame = rowView.convert(list.frameOfCell(atColumn: 0, row: row), from: list)
        cell.scrollSideways(covered: list.covered(ofRow: row), isScrolled: list.sideways > 0)
        if let triangle = rowView.subviews.first(where: { $0.identifier == NSOutlineView.disclosureButtonIdentifier }) {
            triangle.frame = rowView.convert(list.frameOfOutlineCell(atRow: row), from: list)
            // It would stick out of the highlight.
            triangle.isHidden = triangle.frame.midX < OutlineListView.firstLetter
        }
    }

    /// Rows that come into view while the list is scrolled sideways.
    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        placeName(in: rowView, row: row)
    }

    private func scrollSideways(to x: CGFloat) {
        var place = clipView.bounds
        place.origin.x = x
        place.origin.x = clipView.constrainBoundsRect(place).minX
        if place.minX != clipView.bounds.minX {
            clipView.scroll(to: place.origin)
            outlineScrollView.reflectScrolledClipView(clipView)
        }
    }

    /// Scrolls to a row, and sideways if the start of its name isn't in view.
    private func bringIntoView(_ row: Int) {
        list.scrollRowToVisible(row)
        showName(ofRow: row)
    }

    private func showName(ofRow row: Int) {
        // The row may be new, in a folder that was opened for it.
        fitWidth()
        let start = list.start(ofRow: row)
        // How far the list has to be scrolled at least for three letters, and at most for the first one.
        let least = start + OutlineRowCellView.spaceBesideName + OutlineRowCellView.leastNameWidth
            - (list.bounds.width - OutlineListView.margin)
        let most = max(0, start - OutlineListView.firstLetter)
        scrollSideways(to: min(max(clipView.bounds.minX, least), most))
    }

    /// The selected nodes from top to bottom.
    var selectedIDs: [ID] {
        outlineView.selectedRowIndexes.compactMap {
            (outlineView.item(atRow: $0) as? OutlineNodeBox<ID>)?.id
        }
    }

    /// The height of the heading and all rows, with the space below them. AppKit works out the place of the last
    /// one without looking at the others, because all are equally high.
    var rowsHeight: CGFloat {
        let last = outlineView.numberOfRows - 1
        return clipView.headingHeight + (last < 0 ? 0 : outlineView.rect(ofRow: last).maxY + OutlinePresentationMetrics.spaceBelowRows)
    }

    /// Lets SwiftUI ask for the size of the view again. Several calls before it does count as one.
    private func rowsChanged() {
        outlineScrollView.invalidateIntrinsicContentSize()
        // AppKit has made the list a few points wider than the view, and with it the highlight.
        namesChanged()
    }

    /// How much a permanent scroll bar below the rows takes, if there is one.
    var scrollBarHeight: CGFloat {
        outlineScrollView.frame.height - outlineScrollView.contentSize.height
    }

    var visibleRowCount: Int {
        outlineView.numberOfRows
    }

    /// Shows new nodes. Expanded nodes, the selection and the rows in view stay
    /// as they are, also when other nodes appear above them.
    ///
    /// Only what differs is changed. Everything is reloaded only for the first
    /// nodes and when a node moved. The root level is expanded on the first
    /// non-empty load when requested, unless an earlier view of this tree left it otherwise
    /// (`memory`). A node that is expanded without having children shows them once there are some.
    func setNodes(_ nodes: [OutlineNodeSnapshot<ID>], initiallyExpandsRoot: Bool = true) {
        // SwiftUI often passes the same array again, for example after a click.
        guard !sharesStorage(lastNodes, nodes) else {
            return
        }
        let oldNodes = lastNodes
        lastNodes = nodes
        isApplyingState = true
        keepingRowsInPlace {
            if hasAppliedInitialNodes,
               let update = OutlineUpdate(
                   of: rootBoxes,
                   from: oldNodes,
                   to: nodes,
                   boxesByID: boxesByID
               ) {
                apply(update)
            } else {
                if !hasAppliedInitialNodes, !memory.isInUse, initiallyExpandsRoot {
                    memory.expandedIDs = Set(nodes.map(\.id))
                }
                reload(nodes)
            }
        }
        isApplyingState = false
        rowsChanged()
        if !nodes.isEmpty {
            hasAppliedInitialNodes = true
            memory.isInUse = true
        }
        restoreBindingSelectionIfNeeded()
    }

    /// Shows these numbers in the rows. They aren't part of the nodes, because they change on
    /// their own: a new one only changes the text of a row in view, however many nodes there are.
    /// Nil for a list that never has any.
    func setCounts(_ counts: [ID: Int]?) {
        // Takes no time for the same dictionary as before, which SwiftUI often passes.
        guard self.counts != counts else {
            return
        }
        self.counts = counts
        refreshVisibleCells()
        namesChanged()
    }

    /// Shows other marks than those of the nodes, for the few that change more often than
    /// the tree. Only looks at the rows in view, however many nodes there are.
    func setReplacedMarks(_ marks: [ID: OutlineMark]) {
        guard replacedMarks != marks else {
            return
        }
        replacedMarks = marks
        refreshVisibleCells()
        namesChanged()
    }

    /// Shows other details instead of these, such as those with the user's names for the color
    /// labels. Like marks, they only change the rows in view.
    func setReplacedDetails(_ details: [OutlineDetail: OutlineDetail]) {
        guard replacedDetails != details else {
            return
        }
        replacedDetails = details
        refreshVisibleCells()
    }

    /// Replaces all boxes, then expands and selects the same nodes as before.
    private func reload(_ nodes: [OutlineNodeSnapshot<ID>]) {
        let previousSelection = selectedIDs
        rootBoxes = nodes.map { OutlineNodeBox(node: $0) }
        boxesByID.removeAll(keepingCapacity: true)
        rootBoxes.forEach(register)
        memory.expandedIDs.formIntersection(boxesByID.keys)
        awaitingExpansionIDs = memory.expandedIDs
        mayNeedLess = true

        outlineView.reloadData()
        expandAwaiting(rootBoxes)
        needsMeasuring = true
        fitWidth()

        // Reloading keeps the highlight without forcing a scroll: a user who
        // scrolled the tree away stays where they were.
        outlineView.selectRowIndexes(rows(of: previousSelection), byExtendingSelection: false)
    }

    /// The rows of those nodes that have one.
    private func rows(of ids: [ID]) -> IndexSet {
        IndexSet(ids.compactMap { row(for: $0) })
    }

    /// Changes only the rows that differ, so AppKit keeps the expansion and
    /// selection of all others.
    private func apply(_ update: OutlineUpdate<ID>) {
        // Boxes that may get or lose their triangle, and whether they had one.
        var triangles: [(box: OutlineNodeBox<ID>, wasExpandable: Bool)] = []
        for change in update.childChanges {
            if let parent = change.parent {
                triangles.append((parent, parent.isExpandable))
            }
        }
        for (box, node) in update.changedNodes {
            if box.children.isEmpty, box.mayHaveChildren != node.mayHaveChildren {
                triangles.append((box, box.isExpandable))
            }
            box.update(from: node)
        }
        if !update.childChanges.isEmpty {
            // Between these calls, AppKit collects the changes and lays out the
            // rows only once.
            outlineView.beginUpdates()
            update.childChanges.forEach(apply)
            outlineView.endUpdates()
        }
        // AppKit keeps the disclosure triangle of a node until it is reloaded.
        let changedTriangles = triangles.filter { $0.box.isExpandable != $0.wasExpandable }.map(\.box)
        if !changedTriangles.isEmpty {
            // Without this, AppKit lays out all rows in view after each reload.
            outlineView.beginUpdates()
            changedTriangles.forEach { outlineView.reloadItem($0) }
            outlineView.endUpdates()
            for box in changedTriangles where !box.isExpandable && memory.expandedIDs.contains(box.id) {
                awaitingExpansionIDs.insert(box.id)
            }
        }
        // Also those that had a triangle before: the root folder could be expanded all
        // along, but waits for its first subfolders.
        expandAwaiting(triangles.map(\.box))
        if !update.changedNodes.isEmpty {
            refreshVisibleCells()
        }
    }

    private func apply(_ change: OutlineUpdate<ID>.ChildChange) {
        // AppKit reads the new children while it inserts them, so the boxes have
        // to change right before each call.
        var children = change.parent?.children ?? rootBoxes
        func save() {
            if let parent = change.parent {
                parent.children = children
            } else {
                rootBoxes = children
            }
        }
        if !change.removed.isEmpty {
            mayNeedLess = true
            for index in change.removed {
                forget(children[index])
            }
            children.remove(atOffsets: change.removed)
            save()
            outlineView.removeItems(at: change.removed, inParent: change.parent, withAnimation: [])
        }
        if !change.inserted.isEmpty {
            // Build the list in one pass: inserting one by one would move the
            // later children every time.
            var kept = children.makeIterator()
            var merged: [OutlineNodeBox<ID>] = []
            merged.reserveCapacity(children.count + change.inserted.count)
            for (index, node) in change.inserted {
                while merged.count < index, let box = kept.next() {
                    merged.append(box)
                }
                let box = OutlineNodeBox(node: node, parent: change.parent)
                register(box)
                merged.append(box)
            }
            while let box = kept.next() {
                merged.append(box)
            }
            children = merged
            save()
            outlineView.insertItems(
                at: IndexSet(change.inserted.map(\.index)),
                inParent: change.parent,
                withAnimation: []
            )
        }
    }

    private func register(_ box: OutlineNodeBox<ID>) {
        boxesByID[box.id] = box
        box.children.forEach(register)
    }

    private func forget(_ box: OutlineNodeBox<ID>) {
        boxesByID[box.id] = nil
        memory.expandedIDs.remove(box.id)
        awaitingExpansionIDs.remove(box.id)
        loadingTasks.removeValue(forKey: box.id)?.cancel()
        box.children.forEach(forget)
    }

    /// Expands the boxes that wait for it and have a row, and then those inside
    /// them. AppKit can only expand rows that are there already, so what is
    /// inside a collapsed box waits for `outlineViewItemDidExpand`.
    private func expandAwaiting(_ boxes: [OutlineNodeBox<ID>]) {
        // `expandItem` calls `outlineViewItemDidExpand`, which calls this again.
        // Expanding thousands of boxes inside one another is much slower than
        // one after another.
        guard !isExpandingAwaiting, !awaitingExpansionIDs.isEmpty else {
            return
        }
        isExpandingAwaiting = true
        defer { isExpandingAwaiting = false }
        func isAwaiting(_ box: OutlineNodeBox<ID>) -> Bool {
            awaitingExpansionIDs.contains(box.id) && !box.children.isEmpty
        }
        // Reversed, because `popLast` takes from the end: AppKit is also much
        // faster when the rows appear from top to bottom.
        var next = Array(
            boxes.filter { isAwaiting($0) && outlineView.row(forItem: $0) >= 0 }.reversed()
        )
        while let box = next.popLast() {
            outlineView.expandItem(box)
            next += box.children.reversed().filter(isAwaiting)
        }
    }

    /// Updates the cells that exist. All other rows get their text from the data
    /// source when they scroll into view.
    private func refreshVisibleCells() {
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let box = outlineView.item(atRow: row) as? OutlineNodeBox<ID>,
                  rowView.numberOfColumns > 0,
                  let cell = rowView.view(atColumn: 0) as? OutlineRowCellView else {
                return
            }
            configure(cell, for: box)
        }
    }

    private func configure(_ cell: OutlineRowCellView, for box: OutlineNodeBox<ID>) {
        cell.configure(
            symbolName: box.symbolName,
            title: box.title,
            count: counts?[box.id].map { OutlineCount(number: $0, spokenText: spokenCount($0)) },
            mark: replacedMarks[box.id] ?? box.mark,
            detail: box.detail.map { replacedDetails[$0] ?? $0 },
            isLoading: loadingTasks[box.id] != nil
        )
    }

    /// Asks `onExpand` for the children of a node that the user expanded, unless
    /// it is already looking for them.
    ///
    /// Only the outermost node counts: AppKit also expands what was expanded
    /// inside it before, and everything inside it after an Option-click. Asking
    /// for all of those could read thousands of folders.
    private func loadChildren(of box: OutlineNodeBox<ID>) {
        guard let onExpand else {
            return
        }
        if justExpandedIDs.isEmpty {
            // Runs once AppKit is done with the click.
            Task { justExpandedIDs.removeAll() }
        }
        let isOutermost = !isInsideJustExpanded(box)
        justExpandedIDs.insert(box.id)
        guard isOutermost, loadingTasks[box.id] == nil else {
            return
        }
        let id = box.id
        loadingTasks[id] = Task { [weak self] in
            let succeeded = await onExpand(id)
            // The node is gone, or the tree is no longer shown.
            guard !Task.isCancelled else {
                return
            }
            self?.finishLoading(id, succeeded: succeeded)
        }
        refreshVisibleCells()
    }

    private func isInsideJustExpanded(_ box: OutlineNodeBox<ID>) -> Bool {
        var ancestor = box.parent
        while let current = ancestor {
            guard !justExpandedIDs.contains(current.id) else {
                return true
            }
            ancestor = current.parent
        }
        return false
    }

    private func finishLoading(_ id: ID, succeeded: Bool) {
        loadingTasks[id] = nil
        // An open triangle with nothing below it would look like an empty node.
        // Closing it also lets the user try again with one click.
        if !succeeded, let box = boxesByID[id], box.children.isEmpty {
            close(box)
        }
        refreshVisibleCells()
    }

    /// Closes a box without children. Only a root still opens once it has some, unless the
    /// user closed it.
    private func close(_ box: OutlineNodeBox<ID>) {
        let opensLater = box.parent == nil && memory.expandedIDs.contains(box.id)
        if let parent = box.parent, outlineView.row(forItem: box) < 0,
           let index = parent.children.firstIndex(where: { $0 === box }) {
            // Inside a collapsed box, AppKit can't collapse it and would expand it again
            // together with that one. It only forgets that with a new box.
            let node = OutlineNodeSnapshot(
                id: box.id, symbolName: box.symbolName, title: box.title, mark: box.mark, detail: box.detail,
                mayHaveChildren: box.mayHaveChildren, children: []
            )
            apply(OutlineUpdate.ChildChange(
                parent: parent, removed: [index], inserted: [(index, node)]
            ))
            return
        }
        outlineView.collapseItem(box)
        // `outlineViewItemDidCollapse` isn't called if AppKit didn't show it as expanded,
        // for example because the tree was reloaded meanwhile.
        if opensLater {
            memory.expandedIDs.insert(box.id)
            awaitingExpansionIDs.insert(box.id)
        } else {
            memory.expandedIDs.remove(box.id)
            awaitingExpansionIDs.remove(box.id)
        }
    }

    /// Gives up on everything `onExpand` is still looking for.
    func cancelLoading() {
        loadingTasks.values.forEach { $0.cancel() }
        loadingTasks.removeAll()
    }

    /// Scrolls so that the row under the pointer is still there after `change`, or else the first one
    /// in view. AppKit keeps the distance from the top instead, so rows that appear
    /// further up would push everything down.
    private func keepingRowsInPlace(_ change: () -> Void) {
        // Below the toolbar, which covers rows.
        let top = clipView.bounds.minY + clipView.contentInsets.top
        // At the start, the heading stays in view.
        let stayingRow = rowUnderPointer ?? (top > 0 ? outlineView.row(at: NSPoint(x: 1, y: top)) : -1)
        guard let box = outlineView.item(atRow: stayingRow) as? OutlineNodeBox<ID> else {
            change()
            return
        }
        let id = box.id
        let oldY = outlineView.rect(ofRow: stayingRow).minY
        change()
        guard let newRow = row(for: id) else {
            return
        }
        let distance = outlineView.rect(ofRow: newRow).minY - oldY
        if distance != 0 {
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: clipView.bounds.minY + distance))
            outlineScrollView.reflectScrolledClipView(clipView)
        }
    }

    /// The row that a click would go to now.
    private var rowUnderPointer: Int? {
        guard let window = outlineView.window else {
            return nil
        }
        let point = outlineView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        var inView = clipView.bounds
        // The list isn't scrolled sideways, only what is in it.
        inView.origin = NSPoint(x: 0, y: inView.minY + clipView.contentInsets.top)
        inView.size.height -= clipView.contentInsets.top
        let row = inView.contains(point) ? outlineView.row(at: point) : -1
        return row < 0 ? nil : row
    }

    /// Applies the SwiftUI selection binding only when its value changed.
    ///
    /// This lets a user collapse the branch containing the selected folder
    /// (AppKit deselects the hidden row) without the next layout pass reopening
    /// the branch or scrolling back to the selection. If none of the IDs is in the
    /// current snapshot, they aren't remembered, so they can apply when the nodes
    /// appear.
    ///
    /// The same goes for a selection that an earlier view of this tree has shown: what the user has
    /// closed since then stays closed.
    func syncSelectionFromBinding(_ ids: [ID]) {
        guard syncedSelection != ids else {
            return
        }
        let wasShown = memory.shownSelection == ids
        syncedSelection = ids.isEmpty || ids.contains { boxesByID[$0] != nil } ? ids : nil
        memory.shownSelection = syncedSelection
        if wasShown {
            restoreBindingSelectionIfNeeded()
        } else {
            setSelection(ids)
        }
    }

    /// Shows a node that a change put out of view, for example into a closed one: a selected one, or
    /// a new one, which it doesn't select. Each request counts once, so that the user can close that
    /// and scroll away afterwards.
    func reveal(_ request: OutlineReveal<ID>?) {
        guard let request, request.number != memory.lastReveal,
              !request.needsSelection || syncedSelection?.contains(request.id) == true,
              let box = boxesByID[request.id] else {
            return
        }
        memory.lastReveal = request.number
        let previousState = isApplyingState
        isApplyingState = true
        expandAncestors(of: box)
        isApplyingState = previousState
        restoreBindingSelectionIfNeeded()
        show(request.id)
    }

    /// Scrolls to a node, or keeps that for the first layout, which would scroll back to the start.
    private func show(_ id: ID) {
        if laidOutStart == nil {
            awaitingScrollID = id
        } else {
            row(for: id).map(bringIntoView)
        }
    }

    /// Updates selection in the outline without invoking the user callback.
    func setSelection(_ ids: [ID]) {
        let previousState = isApplyingState
        isApplyingState = true
        defer { isApplyingState = previousState }
        for id in ids {
            boxesByID[id].map(expandAncestors)
        }
        let rows = rows(of: ids)
        guard outlineView.selectedRowIndexes != rows else {
            return
        }
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first, let box = outlineView.item(atRow: first) as? OutlineNodeBox<ID> {
            show(box.id)
        }
    }

    /// Leaves the rows where they are on the screen when the list gets higher or lower: its upper or
    /// lower edge only covers them or uncovers more, as the line between the folders and the
    /// collections does. AppKit would move all rows along with the upper edge.
    ///
    /// What is open or selected stays as far in view as it was. At the start and the end of the list,
    /// the rows move as little as possible. With another height of the window, the list moves as a
    /// whole, and the rows with it.
    private func keepRowsOnScreen() {
        let before = outlineScrollView.inViewBefore
        outlineScrollView.inViewBefore = nil
        guard let window = outlineScrollView.window, clipView.bounds.height > 0 else {
            laidOutPlace = nil
            return
        }
        let place = (
            top: outlineScrollView.convert(outlineScrollView.bounds, to: nil).maxY, windowHeight: window.frame.height)
        let oldPlace = laidOutPlace
        laidOutPlace = place
        guard var before, let oldPlace else {
            return
        }
        var y = before.minY
        if oldPlace.windowHeight == place.windowHeight {
            y += oldPlace.top - place.top
        }
        // The toolbar covers the rest.
        let covered = clipView.contentInsets.top
        before.origin = NSPoint(x: 0, y: before.minY + covered)
        before.size.height -= covered
        // Where the list can begin. Each row that stays in view leaves less of it, unless there is no
        // room for that one too.
        let height = clipView.bounds.height
        var places = clipView.start...clipView.end
        let selected = Range(outlineView.rows(in: before))?.filter(outlineView.isRowSelected) ?? []
        for row in selected + (openID.flatMap(row).map { [$0] } ?? []) {
            let part = outlineView.rect(ofRow: row).intersection(before)
            guard !part.isEmpty, part.height <= height - covered else {
                continue
            }
            let showingIt = part.maxY - height...part.minY - covered
            if places.overlaps(showingIt) { places = places.clamped(to: showingIt) }
        }
        y = min(max(y, places.lowerBound), places.upperBound)
        if y != clipView.bounds.minY {
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: y))
            outlineScrollView.reflectScrolledClipView(clipView)
        }
    }

    /// Shows the heading and the first rows until something scrolls away from them. The toolbar
    /// covers the list only once it is in the window. Then it also scrolls to the node that was
    /// selected before, but no further than needed.
    private func keepAtStart() {
        guard clipView.bounds.height > 0 else {
            return
        }
        let start = clipView.start
        if laidOutStart.map({ clipView.bounds.minY <= $0 && $0 != start }) ?? true {
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: start))
            outlineScrollView.reflectScrolledClipView(clipView)
        }
        laidOutStart = start
        if let id = awaitingScrollID, outlineScrollView.window != nil {
            awaitingScrollID = nil
            row(for: id).map(bringIntoView)
        }
    }

    /// The menu for a right-click on a row. As everywhere on the Mac, it is about
    /// the whole selection if the row is part of it, and else only about the row.
    /// Without a row, for example from the keyboard, it is about the selection.
    func menu(forClickedRow row: Int) -> NSMenu {
        let menu = NSMenu()
        fill(menu, forClickedRow: row)
        return menu
    }

    private func fill(_ menu: NSMenu, forClickedRow row: Int) {
        menu.removeAllItems()
        // Otherwise AppKit decides by itself which items are enabled.
        menu.autoenablesItems = false
        var ids = selectedIDs
        if let clicked = (outlineView.item(atRow: row) as? OutlineNodeBox<ID>)?.id, !ids.contains(clicked) {
            ids = [clicked]
        }
        for item in ids.isEmpty ? [] : menuItems?(ids) ?? [] {
            if item.startsGroup {
                menu.addItem(.separator())
            }
            menu.addItem(ClosureMenuItem(item))
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, forClickedRow: outlineView.clickedRow)
    }

    func setExpanded(_ expanded: Bool, for id: ID) {
        guard let box = boxesByID[id], box.isExpandable else {
            return
        }
        let previousState = isApplyingState
        isApplyingState = true
        if expanded {
            outlineView.expandItem(box)
        } else {
            outlineView.collapseItem(box)
        }
        isApplyingState = previousState
        if expanded {
            // Re-expanding a branch that contains the bound selection restores
            // its highlight without reopening anything via a layout pass.
            restoreBindingSelectionIfNeeded()
        }
    }

    /// Selects nodes of the binding's selection again that lost their highlight
    /// while they were hidden, without a user callback or scrolling.
    private func restoreBindingSelectionIfNeeded() {
        guard let syncedSelection else {
            return
        }
        let rows = rows(of: syncedSelection)
        // If something else is selected, SwiftUI is about to pass it on.
        guard rows != outlineView.selectedRowIndexes,
              outlineView.selectedRowIndexes.isSubset(of: rows) else {
            return
        }
        isApplyingState = true
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        isApplyingState = false
    }

    func isExpanded(_ id: ID) -> Bool {
        guard let box = boxesByID[id], box.isExpandable else {
            return false
        }
        return outlineView.isItemExpanded(box)
    }

    func row(for id: ID) -> Int? {
        guard let box = boxesByID[id] else {
            return nil
        }
        let row = outlineView.row(forItem: box)
        return row >= 0 ? row : nil
    }

    private func expandAncestors(of box: OutlineNodeBox<ID>) {
        var ancestors: [OutlineNodeBox<ID>] = []
        var current = box.parent
        while let ancestor = current {
            ancestors.append(ancestor)
            current = ancestor.parent
        }
        for ancestor in ancestors.reversed() where !outlineView.isItemExpanded(ancestor) {
            outlineView.expandItem(ancestor)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else {
            return rootBoxes.count
        }
        guard let box = item as? OutlineNodeBox<ID> else {
            return 0
        }
        return box.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let item {
            guard let box = item as? OutlineNodeBox<ID>,
                  box.children.indices.contains(index) else {
                return NSNull()
            }
            return box.children[index]
        }
        guard rootBoxes.indices.contains(index) else {
            return NSNull()
        }
        return rootBoxes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let box = item as? OutlineNodeBox<ID> else {
            return false
        }
        return expandsOnlyKnown ? !box.children.isEmpty : box.isExpandable
    }

    /// An Option-click doesn't open nodes that nobody has looked into. They would
    /// look empty, because only the clicked one is looked into.
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let box = item as? OutlineNodeBox<ID> else {
            return false
        }
        return !box.children.isEmpty || !isInsideJustExpanded(box)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let box = item as? OutlineNodeBox<ID> else {
            return nil
        }
        let cell: OutlineRowCellView
        if let reused = outlineView.makeView(
            withIdentifier: OutlineRowCellView.reuseIdentifier,
            owner: self
        ) as? OutlineRowCellView {
            cell = reused
        } else {
            cell = OutlineRowCellView(frame: .zero)
            cell.identifier = OutlineRowCellView.reuseIdentifier
        }
        configure(cell, for: box)
        return cell
    }

    // MARK: - Dragging

    /// AppKit asks this when a drag begins on a row. Without an answer, there is none.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard dragging != nil, item is OutlineNodeBox<ID> else {
            return nil
        }
        let item = NSPasteboardItem()
        item.setData(Data(), forType: Self.draggedNode)
        return item
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forItems draggedItems: [Any]
    ) {
        draggedID = draggedItems.count == 1 ? (draggedItems.first as? OutlineNodeBox<ID>)?.id : nil
        dragging?.onDragging(true)
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        endDragging()
    }

    /// Also when the list goes away meanwhile.
    func endDragging() {
        draggedID = nil
        dragging?.onDragging(false)
    }

    /// AppKit proposes a row, or a place between two. The rows are in the order of their names, so only
    /// what they are in counts, and that is highlighted: a node, or the whole tree for the top level.
    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        let target = holder(of: item)
        guard let dragging, let draggedID, dragging.canMove(draggedID, target?.id) else {
            return []
        }
        outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    /// Only after `validateDrop` agreed.
    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int
    ) -> Bool {
        guard let dragging, let draggedID else {
            return false
        }
        dragging.onMove(draggedID, holder(of: item)?.id)
        return true
    }

    /// The node that a drop on this one goes into, or nil for the top level.
    private func holder(of item: Any?) -> OutlineNodeBox<ID>? {
        var holder = item as? OutlineNodeBox<ID>
        while let box = holder, dragging?.holdsOthers(box.id) == false {
            holder = box.parent
        }
        return holder
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !(item is NSNull)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingState, !hasOnlyHiddenSelection() else {
            return
        }
        let ids = selectedIDs
        guard !ids.isEmpty else {
            // A click on empty space. The grid still shows a folder, so the tree
            // keeps showing which one.
            restoreBindingSelectionIfNeeded()
            return
        }
        onSelectionChange?(ids)
    }

    /// Whether the selection only lost nodes that a collapsed one hides. AppKit
    /// deselects those by itself, so that isn't the user's choice.
    private func hasOnlyHiddenSelection() -> Bool {
        guard let syncedSelection else {
            return false
        }
        let selected = Set(selectedIDs)
        let lost = syncedSelection.filter { !selected.contains($0) }
        return !lost.isEmpty
            && selected.isSubset(of: syncedSelection)
            && lost.allSatisfy { row(for: $0) == nil }
    }

    /// AppKit calls this for every expanded item, whether the user clicked its
    /// triangle or this class called `expandItem`.
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let box = notification.userInfo?["NSObject"] as? OutlineNodeBox<ID> else {
            return
        }
        rowsChanged()
        memory.expandedIDs.insert(box.id)
        awaitingExpansionIDs.remove(box.id)
        // Expanding those that wait isn't the user's doing.
        let isUsers = !isApplyingState && !isExpandingAwaiting
        expandAwaiting(box.children)
        if isUsers {
            loadChildren(of: box)
        }
        guard !isApplyingState else {
            return
        }
        restoreBindingSelectionIfNeeded()
    }

    /// Collapsing an item also reports every expanded item inside it, although
    /// AppKit expands those again together with it. They count as expanded, and
    /// can be told by their parent, which is collapsed already. Option-click
    /// really collapses them all but looks the same here, so a later reload
    /// expands them again.
    func outlineViewItemDidCollapse(_ notification: Notification) {
        mayNeedLess = true
        rowsChanged()
        guard let box = notification.userInfo?["NSObject"] as? OutlineNodeBox<ID>,
              box.parent.map(outlineView.isItemExpanded) ?? true else {
            return
        }
        memory.expandedIDs.remove(box.id)
        awaitingExpansionIDs.remove(box.id)
    }
}
