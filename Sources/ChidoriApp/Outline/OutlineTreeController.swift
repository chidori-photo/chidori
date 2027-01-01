import AppKit

/// Shows the nodes of a tree in an `NSOutlineView`, and tells its owner what the user selects, chooses and
/// opens there.
///
/// It is AppKit's data source and delegate, so everything passes through it. What has rules or a state of
/// its own is in a part that doesn't know it: the rows, what is open, what is being looked for, the drag,
/// the names, and the place where the list is scrolled to.
///
/// Keeping this controller outside the SwiftUI wrapper makes expansion,
/// selection and cell behavior testable without rendering a window.
@MainActor
final class OutlineTreeController<ID: Hashable & Sendable>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let scrollView = OutlineScrollView()
    private var list: OutlineListView { scrollView.list }
    var outlineView: NSOutlineView { list }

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
    /// The items that close many nodes, for the row that the user right-clicked, if any (`OutlineClosing`).
    var closingItems: ((ID?) -> [OutlineMenuItem])?
    /// The checkboxes before the names, in place of symbols. A tree has them from the start or never.
    /// Call `refreshCheckboxes` whenever they can look different.
    var checkboxes: OutlineCheckboxes<ID>? {
        didSet { scrollView.hasCheckboxes = checkboxes != nil }
    }
    /// The tooltip of a row, or nil for one that says what the row shows.
    var toolTip: ((ID) -> String?)?
    /// Whether something else has the keyboard, with keys about the highlighted row. It looks as if the
    /// list had it then.
    var leavesKeyboard = false {
        didSet { list.leavesKeyboard = leavesKeyboard }
    }
    /// What VoiceOver and the tooltip say for a number, such as "12 photos and videos".
    var spokenCount: (Int) -> String = { $0.formatted() }
    /// Finds the children of a node that the user expanded. Returns false if that
    /// failed, so that the user can expand the node again.
    var onExpand: ((ID) async -> Bool)?
    /// Whether only nodes with children have a triangle, because nobody looks for more in this list.
    var expandsOnlyKnown = false

    private let boxes = OutlineBoxes<ID>()
    /// What the next view of the same tree has to know.
    private let memory: OutlineMemory<ID>
    private let openNodes: OutlineOpenNodes<ID>
    let childSearch = OutlineChildSearch<ID>()
    private var lastNodes: [OutlineNodeSnapshot<ID>] = []
    /// See `setReplacedMarks`.
    private var replacedMarks: [ID: OutlineMark] = [:]
    /// See `setReplacedDetails`.
    private var replacedDetails: [OutlineDetail: OutlineDetail] = [:]
    /// See `setCounts`.
    private var counts: [ID: Int]?
    /// See `setEditor`.
    private var editor: (rules: OutlineRowEditor<ID>, view: OutlineHostedView)?
    private var longestNames = OutlineLongestNames()
    private var hasAppliedInitialNodes = false
    /// A node to scroll to as soon as the view has a height.
    private var awaitingScrollID: ID?
    /// A node that stays in view as the selected ones do, such as the open one while another is selected.
    var openID: ID?
    /// The selection of the SwiftUI binding, or nil if the tree doesn't show any of
    /// it yet.
    private var syncedSelection: [ID]?
    private var isApplyingState = false
    let drag = OutlineDrag<ID>()

    /// - Parameter memory: Knows which nodes are open, if this tree was shown before.
    init(memory: OutlineMemory<ID> = OutlineMemory()) {
        self.memory = memory
        openNodes = OutlineOpenNodes(memory: memory)
        super.init()
        memory.idsInView = { [weak self] in self?.idsInView ?? [] }
        memory.followInView = { [weak self] in self?.follow($0, isOpen: $1) }
        memory.followClosing = { [weak self] in self?.followClosing(showing: $0) }
        configureList()
    }

    private func configureList() {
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
        list.onCloseInside = { [weak self] in self?.didCloseInside($0) }
        list.onDragLeavesOpen = { [weak self] in self?.memory.keepAll() }
        outlineView.doubleAction = #selector(doubleClick)
        outlineView.registerForDraggedTypes([OutlineDrag<ID>.pasteboardType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)

        scrollView.onLayout = { [weak self] in self?.didLayOut() }
    }

    private func didLayOut() {
        fitNames()
        scrollView.keepRowsOnScreen { openID.flatMap(row) }
        // Not before the list is in a window, whose toolbar covers some of it.
        if scrollView.keepAtStart(), let id = awaitingScrollID, scrollView.window != nil {
            awaitingScrollID = nil
            row(for: id).map(bringIntoView)
        }
    }

    @objc private func choose() {
        let ids = selectedIDs
        // A click on empty space or on a triangle is about no row that is selected.
        let clicked = (outlineView.item(atRow: outlineView.clickedRow) as? OutlineNodeBox<ID>)?.id
        if let editor, clicked == editor.rules.id {
            editor.rules.onClickBeside()
            return
        }
        if let id = ids.first, ids.count == 1, clicked == nil || clicked == id {
            onChoose?(id)
        }
    }

    @objc private func doubleClick() {
        if let box = outlineView.item(atRow: outlineView.clickedRow) as? OutlineNodeBox<ID> {
            onDoubleClick?(box.id)
        }
    }

    /// Gives all rows the same indentation, and the names as much room to scroll sideways as the longest
    /// one needs.
    private func fitNames() {
        longestNames.update(
            from: boxes.roots,
            // Our own set first, because asking AppKit takes longer.
            isOpen: { openNodes.contains($0.id) && list.isItemExpanded($0) },
            roomAtEnd: roomAtEnd)
        scrollView.fitList(names: longestNames.widths, roomAtEnd: usualRoomAtEnd)
    }

    /// What the end of a row usually needs. Always the same for a list, so that no number and no mark
    /// changes the indentation.
    private var usualRoomAtEnd: CGFloat {
        // Beside checkboxes, there are neither marks nor dots so far.
        OutlinePresentationMetrics.roomAtEnd(
            hasMark: checkboxes == nil, hasDot: counts == nil && checkboxes == nil, count: counts == nil ? nil : 1_000)
    }

    private func roomAtEnd(of box: OutlineNodeBox<ID>) -> CGFloat {
        OutlinePresentationMetrics.roomAtEnd(
            hasMark: (replacedMarks[box.id] ?? box.mark)?.symbolName != nil, hasDot: box.detail != nil,
            count: counts?[box.id])
    }

    /// Has the next layout look for the longest names again.
    private func namesChanged() {
        longestNames.rowsChanged()
        scrollView.needsLayout = true
    }

    /// Rows that come into view while the list is scrolled sideways.
    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        scrollView.placeName(in: rowView, row: row)
    }

    /// Scrolls to a row, and sideways if the start of its name isn't in view.
    private func bringIntoView(_ row: Int) {
        list.scrollRowToVisible(row)
        showName(ofRow: row)
    }

    private func showName(ofRow row: Int) {
        // The row may be new, in a folder that was opened for it.
        fitNames()
        scrollView.showName(ofRow: row)
    }

    /// The selected nodes from top to bottom.
    var selectedIDs: [ID] {
        outlineView.selectedRowIndexes.compactMap {
            (outlineView.item(atRow: $0) as? OutlineNodeBox<ID>)?.id
        }
    }

    /// Lets SwiftUI ask for the size of the view again. Several calls before it does count as one.
    private func rowsChanged() {
        scrollView.invalidateIntrinsicContentSize()
        // AppKit has made the list a few points wider than the view, and with it the highlight.
        namesChanged()
    }

    /// The nodes whose rows the user sees now, from top to bottom.
    private var idsInView: [ID] {
        guard outlineView.window != nil else {
            return []
        }
        let rows = outlineView.rows(in: outlineView.visibleRect)
        return (rows.lowerBound..<rows.upperBound).compactMap {
            (outlineView.item(atRow: $0) as? OutlineNodeBox<ID>)?.id
        }
    }

    var visibleRowCount: Int {
        outlineView.numberOfRows
    }

    /// Shows new nodes. Expanded nodes, the selection and the rows in view stay
    /// as they are, also when other nodes appear above them.
    ///
    /// Only what differs is changed. Everything is reloaded only for the first
    /// nodes and when a node moved. The top level is open the first time that there are nodes, and
    /// later what was open before (`memory`). A node that is open without having children shows them
    /// once there are some.
    ///
    /// - Parameter isNarrowed: Whether these are only the nodes that the user looks for, with those they
    ///   are in. All of them are open then, and none can be closed. Afterwards, those are open that were
    ///   before.
    func setNodes(_ nodes: [OutlineNodeSnapshot<ID>], isNarrowed: Bool = false) {
        // SwiftUI often passes the same array again, for example after a click.
        guard !sharesStorage(lastNodes, nodes) || isNarrowed != openNodes.opensAll else {
            return
        }
        // Each letter can change most of the rows, and then it is quicker to load all of them again.
        let changesFew = hasAppliedInitialNodes && !isNarrowed && !openNodes.opensAll
        openNodes.opensAll = isNarrowed
        let oldNodes = lastNodes
        lastNodes = nodes
        isApplyingState = true
        keepingRowsInPlace {
            if changesFew,
               let update = boxes.update(from: oldNodes, to: nodes) {
                apply(update)
            } else {
                if !hasAppliedInitialNodes, !nodes.isEmpty {
                    memory.begin(with: nodes.map(\.id))
                }
                reload(nodes)
            }
        }
        isApplyingState = false
        rowsChanged()
        if !nodes.isEmpty {
            hasAppliedInitialNodes = true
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
        let keepKeyboard = noteKeyboardInEditor()
        boxes.replaceAll(with: nodes)
        openNodes.reset()
        longestNames.rowsAreGone()

        outlineView.reloadData()
        openNodes.openWaiting(boxes.roots, in: outlineView)
        longestNames.rowsChanged()
        fitNames()
        keepKeyboard()

        // Reloading keeps the highlight without forcing a scroll: a user who
        // scrolled the tree away stays where they were.
        select(rows(of: previousSelection))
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
            for box in changedTriangles where !box.isExpandable && openNodes.contains(box.id) {
                openNodes.wait(for: box.id)
            }
        }
        // Also those that had a triangle before: the root folder could be expanded all
        // along, but waits for its first subfolders. And those that are back in the tree.
        let inserted = update.childChanges.flatMap(\.inserted).compactMap { boxes[$0.node.id] }
        openNodes.openWaiting(triangles.map(\.box) + inserted, in: outlineView)
        if !update.changedNodes.isEmpty {
            refreshVisibleCells()
        }
    }

    private func apply(_ change: OutlineUpdate<ID>.ChildChange) {
        if !change.removed.isEmpty {
            longestNames.rowsAreGone()
        }
        boxes.apply(change, to: outlineView) { id in
            openNodes.didLeave(id)
            childSearch.cancel(for: id)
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
            isLoading: childSearch.isRunning(for: box.id),
            toolTip: toolTip?(box.id)
        )
        if let checkboxes, let checkbox = cell.checkbox {
            let id = box.id
            checkbox.show(checkboxes.checkbox(id), of: id) { [weak self] in self?.checkboxes?.startPress(id) ?? {} }
        }
        cell.editor = editor.flatMap { $0.rules.id == box.id ? $0.view : nil }
    }

    /// Only looks at the rows in view, however many nodes there are.
    func refreshCheckboxes() {
        if checkboxes != nil { refreshVisibleCells() }
    }

    /// Puts something in place of a node's name while the user edits that, or takes it away again for nil.
    func setEditor(_ rules: OutlineRowEditor<ID>?) {
        guard rules?.id != editor?.rules.id else {
            return
        }
        let changed = [editor?.rules.id, rules?.id].compactMap { $0 }
        editor = rules.map { ($0, OutlineHostedView($0.content)) }
        editor?.view.onHeight = { [weak self] in self?.editorHeightChanged(changed) }
        refreshVisibleCells()
        editorHeightChanged(changed)
    }

    private func editorHeightChanged(_ ids: [ID]) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            outlineView.noteHeightOfRows(withIndexesChanged: rows(of: ids))
        }
        rowsChanged()
    }

    /// Highlights only these rows. What the user types stays in its field.
    private func select(_ rows: IndexSet) {
        let keepKeyboard = noteKeyboardInEditor()
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
        keepKeyboard()
    }

    /// AppKit takes the keyboard from a field in a row when it loads all rows again or highlights others. This
    /// returns what gives it back, with the same letters selected.
    private func noteKeyboardInEditor() -> () -> Void {
        guard let editor, let window = outlineView.window, let text = window.firstResponder as? NSTextView,
              let field = text.delegate as? NSTextField, field.isDescendant(of: editor.view) else {
            return {}
        }
        let selected = text.selectedRange()
        return { [weak self] in
            guard let self, let row = row(for: editor.rules.id),
                  outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) != nil else {
                return
            }
            if field.currentEditor() == nil {
                window.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = selected
            }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let editor, (item as? OutlineNodeBox<ID>)?.id == editor.rules.id else {
            return OutlinePresentationMetrics.rowHeight
        }
        return max(OutlinePresentationMetrics.rowHeight, editor.view.contentHeight)
    }

    /// Looks for the children of a node that the user expanded.
    private func loadChildren(of box: OutlineNodeBox<ID>) {
        guard let onExpand else {
            return
        }
        let id = box.id
        let began = childSearch.begin(for: box, find: onExpand) { [weak self] succeeded in
            self?.finishLoading(id, succeeded: succeeded)
        }
        if began {
            refreshVisibleCells()
        }
    }

    private func finishLoading(_ id: ID, succeeded: Bool) {
        // An open triangle with nothing below it would look like an empty node.
        // Closing it also lets the user try again with one click.
        if !succeeded, let box = boxes[id], box.children.isEmpty {
            close(box)
        } else {
            openNodes.keep(id)
        }
        refreshVisibleCells()
    }

    /// Closes a box without children. Only a root still opens once it has some, unless the
    /// user closed it.
    private func close(_ box: OutlineNodeBox<ID>) {
        let opensLater = box.parent == nil && openNodes.contains(box.id)
        if let parent = box.parent, outlineView.row(forItem: box) < 0,
           let index = parent.children.firstIndex(where: { $0 === box }) {
            closeHidden([index], in: parent)
            return
        }
        outlineView.collapseItem(box)
        // `outlineViewItemDidCollapse` isn't called if AppKit didn't show it as expanded,
        // for example because the tree was reloaded meanwhile.
        if opensLater {
            openNodes.wait(for: box.id)
        } else {
            openNodes.didClose(box.id)
        }
    }

    /// Closes some of the boxes in a closed one, with everything inside them. AppKit can't, and would
    /// open them again together with that one. It only forgets that with new boxes.
    private func closeHidden(_ indexes: IndexSet, in parent: OutlineNodeBox<ID>) {
        func didClose(_ box: OutlineNodeBox<ID>) {
            openNodes.didClose(box.id)
            box.children.forEach(didClose)
        }
        let closed = indexes.map { parent.children[$0] }
        apply(OutlineUpdate.ChildChange(
            parent: parent, removed: indexes, inserted: zip(indexes, closed).map { ($0, $1.snapshot) }))
        closed.forEach(didClose)
    }

    /// The user closed a node with everything inside. AppKit has done so with what had a row, but not
    /// with what is open inside a closed one.
    private func didCloseInside(_ item: Any?) {
        guard let box = item as? OutlineNodeBox<ID> else {
            return
        }
        let open = IndexSet(box.children.indices.filter { openNodes.contains(box.children[$0].id) })
        if !open.isEmpty { closeHidden(open, in: box) }
        box.children.forEach(didCloseInside)
    }

    /// Opens or closes a node because whoever keeps the memory did.
    private func follow(_ id: ID, isOpen: Bool) {
        // Afterwards, everything is loaded again.
        guard !openNodes.opensAll else {
            return
        }
        // It may not be in the tree yet.
        if isOpen { openNodes.wait(for: id) }
        guard let box = boxes[id] else {
            return
        }
        let previousState = isApplyingState
        isApplyingState = true
        if isOpen {
            openNodes.openWaiting([box], in: outlineView)
        } else if let parent = box.parent, outlineView.row(forItem: box) < 0,
                  let index = parent.children.firstIndex(where: { $0 === box }) {
            // As in `closeHidden`, but what is open inside is open again with it.
            apply(OutlineUpdate.ChildChange(parent: parent, removed: [index], inserted: [(index, box.snapshot)]))
        } else {
            outlineView.collapseItem(box)
        }
        isApplyingState = previousState
        if isOpen { restoreBindingSelectionIfNeeded() }
    }

    /// Closes what whoever keeps the memory has closed at once. AppKit would need a call for each node, and
    /// opens again what was open inside a closed one. It forgets all of that with new boxes.
    private func followClosing(showing id: ID?) {
        // Afterwards, everything is loaded again.
        guard !openNodes.opensAll else {
            return
        }
        let previousState = isApplyingState
        isApplyingState = true
        scrollView.keepingRowsInPlace(staying: id.flatMap(closestRow)?.row) {
            reload(lastNodes)
        } newRow: { item in
            (item as? OutlineNodeBox<ID>).flatMap { closestRow(to: $0.id)?.row }
        }
        isApplyingState = previousState
        rowsChanged()
        restoreBindingSelectionIfNeeded()
        if let shown = id.flatMap(closestRow) { show(shown.id) }
    }

    /// The row of a node, or else of the closest one around it that has one.
    private func closestRow(to id: ID) -> (id: ID, row: Int)? {
        var next = boxes[id]
        while let box = next {
            if let row = row(for: box.id) { return (box.id, row) }
            next = box.parent
        }
        return nil
    }

    /// Leaves the rows in view where they are while others appear above them.
    private func keepingRowsInPlace(_ change: () -> Void) {
        scrollView.keepingRowsInPlace(change) { item in
            (item as? OutlineNodeBox<ID>).flatMap { row(for: $0.id) }
        }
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
        syncedSelection = ids.isEmpty || ids.contains { boxes[$0] != nil } ? ids : nil
        memory.shownSelection = syncedSelection
        if wasShown {
            restoreBindingSelectionIfNeeded()
            // This view is a new one, and begins at the first row.
            ids.first { row(for: $0) != nil }.map(show)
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
              let box = boxes[request.id] else {
            return
        }
        memory.lastReveal = request.number
        let previousState = isApplyingState
        isApplyingState = true
        openNodes.openWay(to: box, in: outlineView)
        isApplyingState = previousState
        restoreBindingSelectionIfNeeded()
        show(request.id)
    }

    /// Scrolls to a node, or keeps that for the first layout, which would scroll back to the start.
    func show(_ id: ID) {
        if !scrollView.isLaidOut {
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
            boxes[id].map { openNodes.openWay(to: $0, in: outlineView) }
        }
        let rows = rows(of: ids)
        guard outlineView.selectedRowIndexes != rows else {
            return
        }
        select(rows)
        if let first = rows.first, let box = outlineView.item(atRow: first) as? OutlineNodeBox<ID> {
            show(box.id)
        }
    }

    /// The menu for a right-click on a row. As everywhere on the Mac, it is about
    /// the whole selection if the row is part of it, and else only about the row.
    /// Without a row, for example from the keyboard, it is about the selection. Not in a list that leaves the
    /// keyboard to something else: there it was a click below the rows, and the highlighted one can be out of view.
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
        let clicked = (outlineView.item(atRow: row) as? OutlineNodeBox<ID>)?.id
        if let clicked {
            if !ids.contains(clicked) { ids = [clicked] }
        } else if leavesKeyboard {
            ids = []
        }
        var items = ids.isEmpty ? [] : menuItems?(ids) ?? []
        if !items.isEmpty, var closing = closingItems?(clicked), !closing.isEmpty {
            if let last = items.last, last.startsGroup {
                // Deleting stays last, and there are no more than three groups (docs/design/menus.md).
                items.insert(contentsOf: closing, at: items.count - 1)
            } else {
                closing[0].startsGroup = true
                items += closing
            }
        }
        for item in items {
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
        guard let box = boxes[id], box.isExpandable else {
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
        select(rows)
        isApplyingState = false
    }

    func isExpanded(_ id: ID) -> Bool {
        guard let box = boxes[id], box.isExpandable else {
            return false
        }
        return outlineView.isItemExpanded(box)
    }

    func row(for id: ID) -> Int? {
        guard let box = boxes[id] else {
            return nil
        }
        let row = outlineView.row(forItem: box)
        return row >= 0 ? row : nil
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        boxes.children(ofItem: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let children = boxes.children(ofItem: item)
        return children.indices.contains(index) ? children[index] : NSNull()
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let box = item as? OutlineNodeBox<ID> else {
            return false
        }
        return expandsOnlyKnown ? !box.children.isEmpty : box.isExpandable
    }

    /// An Option-click doesn't open nodes that nobody has looked into. They would
    /// look empty, because only the clicked one is looked into. While those open that were
    /// open before, no others do.
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let box = item as? OutlineNodeBox<ID> else {
            return false
        }
        if openNodes.isOpeningWaiting {
            return openNodes.opensNow(box)
        }
        return !box.children.isEmpty || !childSearch.isInsideJustOpened(box)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { !openNodes.opensAll }

    /// The triangle.
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { !openNodes.opensAll }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        guard leavesKeyboard else {
            return nil
        }
        let identifier = OutlineRowWithoutKeyboard.reuseIdentifier
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? OutlineRowWithoutKeyboard {
            return reused
        }
        let row = OutlineRowWithoutKeyboard()
        row.identifier = identifier
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let box = item as? OutlineNodeBox<ID> else {
            return nil
        }
        let hasCheckbox = checkboxes != nil
        let cell = outlineView.makeView(
            withIdentifier: hasCheckbox ? OutlineRowCellView.checkboxReuseIdentifier : OutlineRowCellView.reuseIdentifier,
            owner: self
        ) as? OutlineRowCellView ?? OutlineRowCellView(frame: .zero, hasCheckbox: hasCheckbox)
        configure(cell, for: box)
        return cell
    }

    // MARK: - Dragging

    /// AppKit asks this when a drag begins on a row. Without an answer, there is none.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        item is OutlineNodeBox<ID> ? drag.pasteboardItem() : nil
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
        forItems draggedItems: [Any]
    ) {
        drag.begin(with: draggedItems.compactMap { $0 as? OutlineNodeBox<ID> })
    }

    func outlineView(
        _ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        drag.end()
    }

    /// AppKit proposes a row, or a place between two. The rows are in the order of their names, so only
    /// what they are in counts, and that is highlighted: a node, or the whole tree for the top level.
    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard let target = drag.target(at: item as? OutlineNodeBox<ID>) else {
            return []
        }
        outlineView.setDropItem(target.holder, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    /// Only after `validateDrop` agreed.
    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int
    ) -> Bool {
        drag.drop(at: item as? OutlineNodeBox<ID>)
    }

    // MARK: - What AppKit reports

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        // The keys are for the editor in that row, and not about its node.
        (item as? OutlineNodeBox<ID>).map { $0.id != editor?.rules.id } ?? false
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
        // Expanding those that wait isn't the user's doing.
        let isUsers = !isApplyingState && !openNodes.isOpeningWaiting
        // A drag closes again what it opened, and `finishLoading` what nobody could look into.
        let mayFail = onExpand != nil && box.children.isEmpty && box.parent != nil
        openNodes.didOpen(box.id, forNow: isUsers && (drag.isUnderWay || mayFail))
        openNodes.openWaiting(box.children, in: outlineView)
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
    /// can be told by their parent, which is collapsed already. An Option-click
    /// really collapses them all.
    func outlineViewItemDidCollapse(_ notification: Notification) {
        longestNames.rowsAreGone()
        rowsChanged()
        guard let box = notification.userInfo?["NSObject"] as? OutlineNodeBox<ID>,
              list.isClosingInside || box.parent.map(outlineView.isItemExpanded) ?? true else {
            return
        }
        openNodes.didClose(box.id)
    }
}
