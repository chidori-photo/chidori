import AppKit
import SwiftUI

/// One row of the outline. `NSOutlineView` tells its rows apart by object
/// identity, so a row keeps its box while its folder changes.
final class OutlineNodeBox<ID: Hashable & Sendable> {
    let id: ID
    fileprivate(set) var title: String
    fileprivate(set) var mark: OutlineMark?
    fileprivate(set) var detail: OutlineDetail?
    /// Whether it can be expanded although it has no children yet.
    fileprivate(set) var mayHaveChildren: Bool
    // `weak`, because parents already own their children.
    fileprivate weak var parent: OutlineNodeBox<ID>?
    fileprivate(set) var children: [OutlineNodeBox<ID>] = []

    init(node: OutlineNodeSnapshot<ID>, parent: OutlineNodeBox<ID>? = nil) {
        id = node.id
        title = node.title
        mark = node.mark
        detail = node.detail
        mayHaveChildren = node.mayHaveChildren
        self.parent = parent
        children = node.children.map { OutlineNodeBox(node: $0, parent: self) }
    }

    /// Whether it has a disclosure triangle.
    var isExpandable: Bool { mayHaveChildren || !children.isEmpty }

    /// Takes over everything from the node except its children.
    fileprivate func update(from node: OutlineNodeSnapshot<ID>) {
        title = node.title
        mark = node.mark
        detail = node.detail
        mayHaveChildren = node.mayHaveChildren
    }
}

/// What to change in a tree of boxes so that it shows new nodes.
///
/// Finding it changes nothing, so the controller can still reload everything if
/// a node moved.
private struct OutlineUpdate<ID: Hashable & Sendable> {
    /// The changed subfolders of one box, or of the top level if it is nil.
    struct ChildChange {
        let parent: OutlineNodeBox<ID>?
        /// Positions among the old children.
        let removed: IndexSet
        /// Positions among the new children, and the nodes that go there.
        let inserted: [(index: Int, node: OutlineNodeSnapshot<ID>)]
    }

    /// The boxes of all nodes, by ID. Changing the tree adds and removes some.
    private let boxesByID: [ID: OutlineNodeBox<ID>]
    /// Nodes with changes that aren't about their children.
    private(set) var changedNodes: [(box: OutlineNodeBox<ID>, node: OutlineNodeSnapshot<ID>)] = []
    private(set) var childChanges: [ChildChange] = []

    /// Nil if a node moved to another parent or its siblings changed order.
    ///
    /// `boxes` show `oldNodes`. Parts of the tree that both node arrays share are
    /// skipped.
    init?(
        of boxes: [OutlineNodeBox<ID>],
        from oldNodes: [OutlineNodeSnapshot<ID>],
        to nodes: [OutlineNodeSnapshot<ID>],
        boxesByID: [ID: OutlineNodeBox<ID>]
    ) {
        self.boxesByID = boxesByID
        guard compare(boxes, oldNodes, with: nodes, parent: nil) else {
            return nil
        }
    }

    private mutating func compare(
        _ boxes: [OutlineNodeBox<ID>],
        _ oldNodes: [OutlineNodeSnapshot<ID>],
        with nodes: [OutlineNodeSnapshot<ID>],
        parent: OutlineNodeBox<ID>?
    ) -> Bool {
        guard !sharesStorage(oldNodes, nodes) else {
            return true
        }
        // Positions of the nodes that stay. Most updates change no children, and
        // then need no sets.
        var kept = Array(oldNodes.indices)
        var removed = IndexSet()
        if !oldNodes.elementsEqual(nodes, by: { $0.id == $1.id }) {
            let newIDs = Set(nodes.map(\.id))
            removed = IndexSet(oldNodes.indices.filter { !newIDs.contains(oldNodes[$0].id) })
            kept.removeAll { removed.contains($0) }
        }
        var inserted: [(index: Int, node: OutlineNodeSnapshot<ID>)] = []
        var nextKept = 0
        for (index, node) in nodes.enumerated() {
            guard nextKept < kept.count, oldNodes[kept[nextKept]].id == node.id else {
                guard isNew(node) else {
                    return false
                }
                inserted.append((index, node))
                continue
            }
            let box = boxes[kept[nextKept]]
            let oldNode = oldNodes[kept[nextKept]]
            nextKept += 1
            if oldNode.title != node.title || oldNode.mark != node.mark || oldNode.detail != node.detail
                || oldNode.mayHaveChildren != node.mayHaveChildren {
                changedNodes.append((box, node))
            }
            guard compare(
                box.children,
                oldNode.children,
                with: node.children,
                parent: box
            ) else {
                return false
            }
        }
        if !removed.isEmpty || !inserted.isEmpty {
            childChanges.append(ChildChange(parent: parent, removed: removed, inserted: inserted))
        }
        return true
    }

    /// Whether neither the node nor anything inside it is in the tree yet.
    private func isNew(_ node: OutlineNodeSnapshot<ID>) -> Bool {
        boxesByID[node.id] == nil && node.children.allSatisfy(isNew)
    }
}

/// Reusable neutral outline row: an optional mark, a truncating title and an
/// optional detail.
@MainActor
final class OutlineRowCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OutlineRowCell")

    private struct Content: Equatable {
        let title: String
        let mark: OutlineMark?
        let detail: OutlineDetail?
        let isLoading: Bool
        let reducesMotion: Bool
    }

    private let markView = NSImageView()
    /// What the row shows now. Updates of the tree configure all rows in view,
    /// and most of them don't change.
    private var content: Content?
    /// Only made for rows that need it.
    private var progressIndicator: NSProgressIndicator?
    private let titleField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let dotView = NSImageView()
    // Both are 0 without a dot, so that the title gets the space.
    private lazy var dotWidth = dotView.widthAnchor.constraint(equalToConstant: 0)
    private lazy var dotGap = detailField.leadingAnchor.constraint(equalTo: dotView.trailingAnchor)
    // Only one of the two is active, so a tree without marks has no gap.
    private lazy var titleAfterMark = titleField.leadingAnchor.constraint(
        equalTo: markView.trailingAnchor, constant: 4
    )
    private lazy var titleAtEdge = titleField.leadingAnchor.constraint(
        equalTo: leadingAnchor, constant: 2
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureSubviews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureSubviews()
    }

    /// The user can turn on Reduce Motion while the row is in view. AppKit calls
    /// this through its Objective-C name, which `@objc` gives it.
    @objc private func displayOptionsChanged() {
        guard let content else {
            return
        }
        configure(
            title: content.title,
            mark: content.mark,
            detail: content.detail,
            isLoading: content.isLoading
        )
    }

    private func configureSubviews() {
        // An observer added this way needs no removal; it ends with the view.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        identifier = Self.reuseIdentifier
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailField.translatesAutoresizingMaskIntoConstraints = false
        detailField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        // The secondary color would be too pale for small text on the sidebar's gray.
        detailField.textColor = .labelColor
        detailField.alignment = .right
        detailField.maximumNumberOfLines = 1
        detailField.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailField.setContentHuggingPriority(.required, for: .horizontal)

        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        dotView.imageScaling = .scaleProportionallyUpOrDown

        markView.translatesAutoresizingMaskIntoConstraints = false
        markView.symbolConfiguration = .init(textStyle: .body, scale: .small)

        // The row's own label says all of it in words, "Red label" instead of "Red".
        // VoiceOver doesn't read these views but the cell inside each.
        for part in [markView, titleField, dotView, detailField] {
            part.cell?.setAccessibilityElement(false)
        }

        addSubview(markView)
        addSubview(titleField)
        addSubview(dotView)
        addSubview(detailField)
        NSLayoutConstraint.activate([
            markView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            markView.centerYAnchor.constraint(equalTo: centerYAnchor),
            markView.widthAnchor.constraint(equalToConstant: 16),
            markView.heightAnchor.constraint(equalToConstant: 16),
            titleAtEdge,
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            detailField.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotWidth,
            dotView.heightAnchor.constraint(equalToConstant: OutlinePresentationMetrics.dotSize),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            dotGap,
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: dotView.leadingAnchor, constant: -6),
        ])
    }

    var titleText: String {
        titleField.stringValue
    }

    /// The name of the shown symbol, or nil if there is none or something moves.
    private(set) var symbolName: String?

    var showsProgress: Bool {
        progressIndicator?.isHidden == false
    }

    var detailText: String? {
        detailField.isHidden ? nil : detailField.stringValue
    }

    /// - Parameter isLoading: Whether the row's children are being looked for.
    /// - Parameter reducesMotion: Whether the user turned on Reduce Motion.
    func configure(
        title: String,
        mark: OutlineMark? = nil,
        detail: OutlineDetail?,
        isLoading: Bool = false,
        reducesMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        let content = Content(
            title: title,
            mark: mark,
            detail: detail,
            isLoading: isLoading,
            reducesMotion: reducesMotion
        )
        guard content != self.content else {
            return
        }
        self.content = content
        titleField.stringValue = title
        show(mark, reducesMotion: reducesMotion)
        let shownDetail = isLoading ? "Loading…" : detail?.text ?? ""
        let dotColor = isLoading ? nil : detail?.dotColor
        dotView.contentTintColor = dotColor
        dotView.isHidden = dotColor == nil
        dotWidth.constant = dotColor == nil ? 0 : OutlinePresentationMetrics.dotSize
        dotGap.constant = dotColor == nil ? 0 : 3
        detailField.stringValue = shownDetail
        detailField.isHidden = shownDetail.isEmpty
        toolTip = mark?.text
        setAccessibilityLabel(OutlineNodeSnapshot<Int>.accessibilityLabel(
            of: [title, mark?.text, detail?.spokenText, isLoading ? "loading subfolders" : nil]
        ))
    }

    private func show(_ mark: OutlineMark?, reducesMotion: Bool) {
        switch mark?.shape {
        case .symbol(let name):
            symbolName = name
        case .progress where reducesMotion:
            symbolName = "arrow.triangle.2.circlepath"
        case .progress, nil:
            symbolName = nil
        }
        markView.image = symbolName.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
        }
        let moves = mark?.shape == .progress && !reducesMotion
        if moves {
            let indicator = progressIndicator ?? makeProgressIndicator()
            indicator.isHidden = false
            indicator.startAnimation(nil)
        } else {
            progressIndicator?.stopAnimation(nil)
            progressIndicator?.isHidden = true
        }
        // Deactivate one before the other, because they contradict each other.
        if mark == nil {
            titleAfterMark.isActive = false
            titleAtEdge.isActive = true
        } else {
            titleAtEdge.isActive = false
            titleAfterMark.isActive = true
        }
    }

    private func makeProgressIndicator() -> NSProgressIndicator {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.setAccessibilityElement(false)
        indicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: markView.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: markView.centerYAnchor),
        ])
        progressIndicator = indicator
        return indicator
    }
}

/// One item of the menu that a right-click opens.
struct OutlineMenuItem {
    let title: String
    let isEnabled: Bool
    var isChecked = false
    var image: NSImage?
    /// If there are any, the item opens a menu with them and does nothing itself.
    var submenu: [OutlineMenuItem] = []
    var action: @MainActor () -> Void = {}
}

/// An `NSMenuItem` normally sends a message to a target object. This one is its
/// own target and runs a closure.
@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ item: OutlineMenuItem) {
        run = item.action
        super.init(title: item.title, action: #selector(choose), keyEquivalent: "")
        target = self
        isEnabled = item.isEnabled
        state = item.isChecked ? .on : .off
        image = item.image
        if !item.submenu.isEmpty {
            let menu = NSMenu()
            // Otherwise AppKit decides by itself which items are enabled.
            menu.autoenablesItems = false
            item.submenu.forEach { menu.addItem(ClosureMenuItem($0)) }
            submenu = menu
        }
    }

    required init(coder: NSCoder) {
        fatalError("Menu items are only made in code")
    }

    @objc private func choose() {
        run()
    }
}

/// Scroll view that reports layout changes so the outline column can fill the
/// pane or widen for deep trees while horizontal scrolling stays available.
@MainActor
final class OutlineScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Owns an `NSOutlineView` and maps stable-ID snapshots to its data source.
///
/// Keeping this controller outside the SwiftUI wrapper makes expansion,
/// selection and cell behavior testable without rendering a window.
@MainActor
final class OutlineTreeController<ID: Hashable & Sendable>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private let outlineScrollView = OutlineScrollView()
    let outlineView = NSOutlineView()

    var scrollView: NSScrollView {
        outlineScrollView
    }

    /// Gets the selected nodes from top to bottom.
    var onSelectionChange: (([ID]) -> Void)?
    /// The menu for the nodes that the user right-clicked.
    var menuItems: (([ID]) -> [OutlineMenuItem])?
    /// Finds the children of a node that the user expanded. Returns false if that
    /// failed, so that the user can expand the node again.
    var onExpand: ((ID) async -> Bool)?

    private let outlineColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
    private var rootBoxes: [OutlineNodeBox<ID>] = []
    private var boxesByID: [ID: OutlineNodeBox<ID>] = [:]
    /// Every node that is expanded, including those inside a collapsed one and
    /// those that have no children at the moment. `outlineViewItemDidExpand` and
    /// `outlineViewItemDidCollapse` keep it current, because asking AppKit about
    /// tens of thousands of rows on every update is slow.
    private var expandedIDs = Set<ID>()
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
    /// How deep the rows reach that were shown since the last reload, for their
    /// width. Folders inside a collapsed one don't count until it is expanded.
    private var maxDepth = 0 {
        didSet {
            if maxDepth > oldValue {
                fitColumnWidth()
            }
        }
    }
    private var hasAppliedInitialNodes = false
    /// The selection of the SwiftUI binding, or nil if the tree doesn't show any of
    /// it yet.
    private var syncedSelection: [ID]?
    private var isApplyingState = false
    /// The column width for a tree that is too deep for the pane.
    private var scrollingColumnWidth: CGFloat { columnWidth(forDeepestRow: 220) }

    /// - Parameter content: The space for the triangle, the mark, the title and
    ///   the detail of the deepest row.
    private func columnWidth(forDeepestRow content: CGFloat) -> CGFloat {
        content + CGFloat(maxDepth) * OutlinePresentationMetrics.indentationPerLevel
    }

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

        outlineScrollView.documentView = outlineView
        outlineScrollView.hasVerticalScroller = true
        // Deep untrusted folder trees can outgrow the pane width; keep the
        // title reachable with horizontal scrolling instead of clipping it.
        outlineScrollView.hasHorizontalScroller = true
        outlineScrollView.autohidesScrollers = true
        outlineScrollView.drawsBackground = false
        outlineScrollView.borderType = .noBorder
        outlineScrollView.onLayout = { [weak self] in
            self?.fitColumnWidth()
        }
    }

    private func fitColumnWidth() {
        let viewport = outlineScrollView.contentSize.width
        // NSOutlineView extends its cell views 16 pt past the column width, and
        // a sidebar draws the selection 10 pt narrower than the row on each side.
        // Without room for both, a right-aligned detail would stand outside the
        // selection.
        let overhang: CGFloat = 16 + 10
        // Scroll sideways only if the deepest title would get too short next to
        // the longest color label. In a sidebar of 260 points, that is at more
        // than six levels below the root, also next to a scroll bar.
        let fits = columnWidth(forDeepestRow: 140) + overhang <= viewport
        let documentWidth = fits ? viewport : max(viewport, scrollingColumnWidth + overhang)
        let columnWidth = max(0, documentWidth - overhang)
        if abs(outlineColumn.width - columnWidth) > 0.5 {
            outlineColumn.width = columnWidth
        }
        if abs(outlineView.frame.width - documentWidth) > 0.5 {
            outlineView.setFrameSize(
                NSSize(width: documentWidth, height: outlineView.frame.height)
            )
        }
    }

    /// Makes room for the rows inside a box that is expanded.
    private func makeRoomForChildren(of box: OutlineNodeBox<ID>) {
        // Every box knows the one it is in, so this counts the levels above.
        let depth = sequence(first: box, next: \.parent).reduce(0) { count, _ in count + 1 }
        maxDepth = max(maxDepth, depth)
    }

    /// The selected nodes from top to bottom.
    var selectedIDs: [ID] {
        outlineView.selectedRowIndexes.compactMap {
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
    /// nodes and when a node moved. The root level is expanded on the first
    /// non-empty load when requested, and a node that is expanded without having
    /// children shows them once there are some.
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
                if !hasAppliedInitialNodes, initiallyExpandsRoot {
                    expandedIDs = Set(nodes.map(\.id))
                }
                reload(nodes)
            }
        }
        isApplyingState = false
        if !nodes.isEmpty {
            hasAppliedInitialNodes = true
        }
        restoreBindingSelectionIfNeeded()
    }

    /// Shows other marks than those of the nodes, for the few that change more often than
    /// the tree. Only looks at the rows in view, however many nodes there are.
    func setReplacedMarks(_ marks: [ID: OutlineMark]) {
        guard replacedMarks != marks else {
            return
        }
        replacedMarks = marks
        refreshVisibleCells()
    }

    /// Replaces all boxes, then expands and selects the same nodes as before.
    private func reload(_ nodes: [OutlineNodeSnapshot<ID>]) {
        let previousSelection = selectedIDs
        rootBoxes = nodes.map { OutlineNodeBox(node: $0) }
        boxesByID.removeAll(keepingCapacity: true)
        rootBoxes.forEach(register)
        expandedIDs.formIntersection(boxesByID.keys)
        awaitingExpansionIDs = expandedIDs
        maxDepth = 0

        outlineView.reloadData()
        expandAwaiting(rootBoxes)
        fitColumnWidth()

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
            for box in changedTriangles where !box.isExpandable && expandedIDs.contains(box.id) {
                awaitingExpansionIDs.insert(box.id)
            }
            expandAwaiting(changedTriangles)
        }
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
            if let parent = change.parent, outlineView.isItemExpanded(parent) {
                makeRoomForChildren(of: parent)
            }
        }
    }

    private func register(_ box: OutlineNodeBox<ID>) {
        boxesByID[box.id] = box
        box.children.forEach(register)
    }

    private func forget(_ box: OutlineNodeBox<ID>) {
        boxesByID[box.id] = nil
        expandedIDs.remove(box.id)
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
            title: box.title,
            mark: replacedMarks[box.id] ?? box.mark,
            detail: box.detail,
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
        if !succeeded, let box = boxesByID[id], box.children.isEmpty, box.isExpandable {
            outlineView.collapseItem(box)
        }
        refreshVisibleCells()
    }

    /// Gives up on everything `onExpand` is still looking for.
    func cancelLoading() {
        loadingTasks.values.forEach { $0.cancel() }
        loadingTasks.removeAll()
    }

    /// Scrolls so that the first row in view is still there after `change`.
    /// AppKit keeps the distance from the top instead, so rows that appear
    /// further up would push everything down.
    private func keepingRowsInPlace(_ change: () -> Void) {
        let clipView = outlineScrollView.contentView
        let firstRow = outlineView.row(at: NSPoint(x: 1, y: clipView.bounds.minY))
        guard clipView.bounds.minY > 0,
              let box = outlineView.item(atRow: firstRow) as? OutlineNodeBox<ID> else {
            change()
            return
        }
        let id = box.id
        let oldY = outlineView.rect(ofRow: firstRow).minY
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

    /// Applies the SwiftUI selection binding only when its value changed.
    ///
    /// This lets a user collapse the branch containing the selected folder
    /// (AppKit deselects the hidden row) without the next layout pass reopening
    /// the branch or scrolling back to the selection. If none of the IDs is in the
    /// current snapshot, they aren't remembered, so they can apply when the nodes
    /// appear.
    func syncSelectionFromBinding(_ ids: [ID]) {
        guard syncedSelection != ids else {
            return
        }
        syncedSelection = ids.isEmpty || ids.contains { boxesByID[$0] != nil } ? ids : nil
        setSelection(ids)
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
        if let first = rows.first {
            outlineView.scrollRowToVisible(first)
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
        return box.isExpandable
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
        expandedIDs.insert(box.id)
        awaitingExpansionIDs.remove(box.id)
        makeRoomForChildren(of: box)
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
        guard let box = notification.userInfo?["NSObject"] as? OutlineNodeBox<ID>,
              box.parent.map(outlineView.isItemExpanded) ?? true else {
            return
        }
        expandedIDs.remove(box.id)
        awaitingExpansionIDs.remove(box.id)
    }
}

/// SwiftUI host for the shared AppKit outline presentation kit.
@MainActor
struct OutlineTreeView<ID: Hashable & Sendable>: NSViewRepresentable {
    let nodes: [OutlineNodeSnapshot<ID>]
    /// See `OutlineTreeController.setReplacedMarks`.
    var replacedMarks: [ID: OutlineMark] = [:]
    /// The selected nodes from top to bottom.
    let selection: Binding<[ID]>
    let accessibilityLabel: String
    var initiallyExpandsRoot: Bool = true
    /// Finds the children of a node that the user expanded, and returns false if
    /// that failed. See `OutlineTreeController.onExpand`.
    var onExpand: ((ID) async -> Bool)?
    /// The menu for the nodes that the user right-clicked.
    var menuItems: (([ID]) -> [OutlineMenuItem])?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator.controller
        wireCallbacks(controller)
        controller.setNodes(nodes, initiallyExpandsRoot: initiallyExpandsRoot)
        controller.setReplacedMarks(replacedMarks)
        controller.syncSelectionFromBinding(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
        return controller.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let controller = context.coordinator.controller
        wireCallbacks(controller)
        controller.setNodes(nodes, initiallyExpandsRoot: initiallyExpandsRoot)
        controller.setReplacedMarks(replacedMarks)
        controller.syncSelectionFromBinding(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
    }

    /// SwiftUI calls this when the view goes away.
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.controller.cancelLoading()
    }

    private func wireCallbacks(_ controller: OutlineTreeController<ID>) {
        controller.onExpand = onExpand
        controller.menuItems = menuItems
        let binding = selection
        controller.onSelectionChange = { ids in
            if binding.wrappedValue != ids {
                binding.wrappedValue = ids
            }
        }
    }

    @MainActor
    final class Coordinator {
        let controller = OutlineTreeController<ID>()
    }
}

#if DEBUG
#Preview("Outline") {
    OutlineTreeView(
        nodes: FolderList(rows: PreviewFixtures.folderRows()).nodes,
        selection: .constant([1]),
        accessibilityLabel: "Folders"
    )
    .frame(width: 280, height: 320)
}

/// Expand "Trips" to see its row while it is loading.
#Preview("Outline: folder that takes long") {
    OutlineTreeView(
        nodes: [
            OutlineNodeSnapshot(id: 1, title: "Library", detail: "Not indexed", children: [
                OutlineNodeSnapshot(
                    id: 2, title: "Trips", detail: "Not indexed", mayHaveChildren: true, children: []
                ),
            ]),
        ],
        selection: .constant([]),
        accessibilityLabel: "Folders",
        onExpand: { _ in
            try? await Task.sleep(for: .seconds(60))
            return false
        }
    )
    .frame(width: 280, height: 320)
}
#endif
