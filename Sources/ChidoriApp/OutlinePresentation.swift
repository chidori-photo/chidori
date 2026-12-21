import AppKit
import SwiftUI

/// One presentation node in a shared outline tree.
///
/// The kit is deliberately independent of domain types: callers adapt folder,
/// keyword or other rows into immutable snapshots, and stable `id` values let
/// the controller preserve expansion and selection across reloads.
struct OutlineNodeSnapshot<ID: Hashable & Sendable>: Equatable {
    let id: ID
    let title: String
    let detail: String?
    let children: [OutlineNodeSnapshot<ID>]

    init(id: ID, title: String, detail: String?, children: [OutlineNodeSnapshot<ID>]) {
        self.id = id
        self.title = title
        self.detail = detail
        self.children = children
    }

    /// Plain VoiceOver text for one row: title plus optional state/detail.
    var accessibilityLabel: String {
        guard let detail, !detail.isEmpty else {
            return title
        }
        return "\(title), \(detail)"
    }
}

/// Flat parent-linked row input used to build outline nodes.
///
/// Rows keep their input order among siblings. Duplicate IDs are ignored, rows
/// whose parent is missing become roots, and rows not reachable from any root
/// (including pure cycles and their attached descendants) are omitted.
struct OutlineFlatRow<ID: Hashable & Sendable>: Equatable {
    let id: ID
    let parentID: ID?
    let title: String
    let detail: String?

    init(id: ID, parentID: ID?, title: String, detail: String?) {
        self.id = id
        self.parentID = parentID
        self.title = title
        self.detail = detail
    }
}

extension OutlineNodeSnapshot {
    static func makeTree(from rows: [OutlineFlatRow<ID>]) -> [OutlineNodeSnapshot<ID>] {
        var uniqueRows: [OutlineFlatRow<ID>] = []
        var allIDs = Set<ID>()
        uniqueRows.reserveCapacity(rows.count)
        for row in rows where allIDs.insert(row.id).inserted {
            uniqueRows.append(row)
        }

        var childrenByParent: [ID: [OutlineFlatRow<ID>]] = [:]
        for row in uniqueRows {
            if let parentID = row.parentID {
                childrenByParent[parentID, default: []].append(row)
            }
        }

        // A row whose parent is absent is treated as a root. Rows not
        // reachable from any root (cycles and their descendants) are omitted
        // and the visited set prevents infinite recursion.
        let roots = uniqueRows.filter { row in
            guard let parentID = row.parentID else {
                return true
            }
            return !allIDs.contains(parentID)
        }

        var visited = Set<ID>()
        func build(_ row: OutlineFlatRow<ID>) -> OutlineNodeSnapshot<ID>? {
            guard visited.insert(row.id).inserted else {
                return nil
            }
            let children = (childrenByParent[row.id] ?? []).compactMap(build)
            return OutlineNodeSnapshot(
                id: row.id,
                title: row.title,
                detail: row.detail,
                children: children
            )
        }
        return roots.compactMap(build)
    }
}

/// Shared metrics for outline rows so folder and keyword trees stay consistent.
enum OutlinePresentationMetrics {
    static let rowHeight: CGFloat = 28
    static let indentationPerLevel: CGFloat = 12
}

private final class OutlineNodeBox<ID: Hashable & Sendable> {
    let snapshot: OutlineNodeSnapshot<ID>
    fileprivate weak var parent: OutlineNodeBox<ID>?
    private(set) var children: [OutlineNodeBox<ID>] = []

    init(snapshot: OutlineNodeSnapshot<ID>, parent: OutlineNodeBox<ID>? = nil) {
        self.snapshot = snapshot
        self.parent = parent
        self.children = snapshot.children.map { OutlineNodeBox(snapshot: $0, parent: self) }
    }
}

/// Reusable neutral outline row: truncating title plus optional secondary state.
@MainActor
final class OutlineRowCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OutlineRowCell")

    private let titleField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureSubviews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureSubviews()
    }

    private func configureSubviews() {
        identifier = Self.reuseIdentifier
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailField.translatesAutoresizingMaskIntoConstraints = false
        detailField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailField.textColor = .secondaryLabelColor
        detailField.alignment = .right
        detailField.maximumNumberOfLines = 1
        detailField.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailField.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(titleField)
        addSubview(detailField)
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            detailField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: detailField.leadingAnchor, constant: -6),
        ])
    }

    var titleText: String {
        titleField.stringValue
    }

    var detailText: String? {
        detailField.isHidden ? nil : detailField.stringValue
    }

    func configure(title: String, detail: String?) {
        titleField.stringValue = title
        if let detail, !detail.isEmpty {
            detailField.stringValue = detail
            detailField.isHidden = false
        } else {
            detailField.stringValue = ""
            detailField.isHidden = true
        }
        let label = detail.flatMap { $0.isEmpty ? nil : "\(title), \($0)" } ?? title
        setAccessibilityLabel(label)
    }
}

/// Scroll view that reports layout changes so the outline column can fill the
/// pane or widen for deep trees while horizontal scrolling stays available.
@MainActor
private final class OutlineScrollView: NSScrollView {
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
final class OutlineTreeController<ID: Hashable & Sendable>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let outlineScrollView = OutlineScrollView()
    let outlineView = NSOutlineView()

    var scrollView: NSScrollView {
        outlineScrollView
    }

    var onSelectionChange: ((ID?) -> Void)?

    private let outlineColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
    private var rootBoxes: [OutlineNodeBox<ID>] = []
    private var boxesByID: [ID: OutlineNodeBox<ID>] = [:]
    private var preorderIDs: [ID] = []
    private var expandedIDs = Set<ID>()
    private var lastNodes: [OutlineNodeSnapshot<ID>]?
    private var hasAppliedInitialNodes = false
    private var hasSyncedBindingSelection = false
    private var lastSyncedBindingSelection: ID?
    private var isApplyingState = false
    private var requiredColumnWidth: CGFloat = 260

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
        outlineView.rowHeight = OutlinePresentationMetrics.rowHeight
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.indentationPerLevel = OutlinePresentationMetrics.indentationPerLevel
        outlineView.columnAutoresizingStyle = .noColumnAutoresizing
        outlineView.selectionHighlightStyle = .regular
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.autosaveExpandedItems = false
        outlineView.backgroundColor = .clear
        outlineView.usesAlternatingRowBackgroundColors = false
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
        // NSOutlineView extends its cell views 16 pt past the column width;
        // reserve that overhang in the document so right-aligned state text is
        // never clipped at the pane edge.
        let overhang: CGFloat = 16
        let documentWidth = max(viewport, requiredColumnWidth + overhang)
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

    private static func maxDepth(of nodes: [OutlineNodeSnapshot<ID>], depth: Int = 0) -> Int {
        var result = depth
        for node in nodes {
            if !node.children.isEmpty {
                result = max(result, maxDepth(of: node.children, depth: depth + 1))
            }
        }
        return result
    }

    var selectedID: ID? {
        let row = outlineView.selectedRow
        guard row >= 0,
              let box = outlineView.item(atRow: row) as? OutlineNodeBox<ID> else {
            return nil
        }
        return box.snapshot.id
    }

    var visibleRowCount: Int {
        outlineView.numberOfRows
    }

    /// Replaces the tree while preserving expanded branches and selection by
    /// stable ID. Root-level nodes are expanded on the first non-empty load
    /// when requested, and a root that was marked expanded while still a leaf
    /// stays expanded once children are discovered.
    func setNodes(_ nodes: [OutlineNodeSnapshot<ID>], initiallyExpandsRoot: Bool = true) {
        if lastNodes == nodes {
            return
        }
        let previousSelection = selectedID
        let previousExpanded: Set<ID>
        if hasAppliedInitialNodes {
            let currentlyExpanded = Set(boxesByID.compactMap { id, box in
                outlineView.isItemExpanded(box) ? id : nil
            })
            let pendingRootIDs = expandedIDs.filter { id in
                boxesByID[id]?.children.isEmpty == true
            }
            previousExpanded = currentlyExpanded.union(pendingRootIDs)
        } else {
            previousExpanded = []
        }

        var roots: [OutlineNodeBox<ID>] = []
        var newByID: [ID: OutlineNodeBox<ID>] = [:]
        var newPreorder: [ID] = []
        func add(_ box: OutlineNodeBox<ID>) {
            newByID[box.snapshot.id] = box
            newPreorder.append(box.snapshot.id)
            box.children.forEach(add)
        }
        roots.reserveCapacity(nodes.count)
        for node in nodes {
            let box = OutlineNodeBox<ID>(snapshot: node)
            roots.append(box)
            add(box)
        }
        rootBoxes = roots
        boxesByID = newByID
        preorderIDs = newPreorder
        requiredColumnWidth = max(
            260,
            220 + CGFloat(Self.maxDepth(of: nodes)) * OutlinePresentationMetrics.indentationPerLevel
        )

        let targetExpanded: Set<ID>
        if !hasAppliedInitialNodes && initiallyExpandsRoot {
            targetExpanded = Set(nodes.map(\.id))
        } else {
            targetExpanded = previousExpanded.intersection(newByID.keys)
        }

        isApplyingState = true
        outlineView.reloadData()
        // Parent-first expansion: preorder IDs guarantee an ancestor is
        // expanded before any nested child row exists.
        for id in preorderIDs where targetExpanded.contains(id) {
            guard let box = boxesByID[id], !box.children.isEmpty else {
                continue
            }
            outlineView.expandItem(box)
        }
        expandedIDs = targetExpanded
        fitColumnWidth()

        if let previousSelection, let box = boxesByID[previousSelection] {
            expandAncestors(of: box)
            let row = outlineView.row(forItem: box)
            if row >= 0 {
                // Reloads preserve the highlight without forcing a scroll:
                // a user who scrolled the tree away stays where they were.
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                outlineView.deselectAll(nil)
            }
        } else {
            outlineView.deselectAll(nil)
        }
        isApplyingState = false
        lastNodes = nodes
        if !nodes.isEmpty {
            hasAppliedInitialNodes = true
        }
        restoreBindingSelectionIfNeeded()
    }

    /// Applies the SwiftUI selection binding only when its value changed.
    ///
    /// This lets a user collapse the branch containing the selected folder
    /// (AppKit deselects the hidden row) without the next layout pass reopening
    /// the branch or scrolling back to the selection. An ID that is not in the
    /// current snapshot is not cached, so it can apply when the node appears.
    func syncSelectionFromBinding(_ id: ID?) {
        if hasSyncedBindingSelection && lastSyncedBindingSelection == id {
            return
        }
        if let id, boxesByID[id] == nil {
            hasSyncedBindingSelection = false
            lastSyncedBindingSelection = nil
            setSelection(nil)
            return
        }
        hasSyncedBindingSelection = true
        lastSyncedBindingSelection = id
        setSelection(id)
    }

    /// Updates selection in the outline without invoking the user callback.
    func setSelection(_ id: ID?) {
        let previousState = isApplyingState
        isApplyingState = true
        defer { isApplyingState = previousState }
        guard let id, let box = boxesByID[id] else {
            if outlineView.selectedRow >= 0 {
                outlineView.deselectAll(nil)
            }
            return
        }
        expandAncestors(of: box)
        let row = outlineView.row(forItem: box)
        guard row >= 0 else {
            return
        }
        if outlineView.selectedRow == row {
            return
        }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
    }

    func setExpanded(_ expanded: Bool, for id: ID) {
        guard let box = boxesByID[id], !box.children.isEmpty else {
            return
        }
        let previousState = isApplyingState
        isApplyingState = true
        if expanded {
            outlineView.expandItem(box)
            expandedIDs.insert(id)
        } else {
            outlineView.collapseItem(box)
            expandedIDs.remove(id)
        }
        isApplyingState = previousState
        if expanded {
            // Re-expanding a branch that contains the bound selection restores
            // its highlight without reopening anything via a layout pass.
            restoreBindingSelectionIfNeeded()
        }
    }

    /// If the cached binding selection is present and visible but AppKit has
    /// no selected row (for example after an ancestor was collapsed), select
    /// it again without emitting a user callback or scrolling.
    private func restoreBindingSelectionIfNeeded() {
        guard hasSyncedBindingSelection,
              let id = lastSyncedBindingSelection,
              outlineView.selectedRow < 0,
              let box = boxesByID[id] else {
            return
        }
        let row = outlineView.row(forItem: box)
        guard row >= 0 else {
            return
        }
        isApplyingState = true
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isApplyingState = false
    }

    func isExpanded(_ id: ID) -> Bool {
        guard let box = boxesByID[id], !box.children.isEmpty else {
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
            expandedIDs.insert(ancestor.snapshot.id)
        }
    }

    private func recordExpandedState() {
        expandedIDs = Set(
            boxesByID.compactMap { id, box in
                outlineView.isItemExpanded(box) ? id : nil
            }
        )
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
        return !box.children.isEmpty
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
        cell.configure(title: box.snapshot.title, detail: box.snapshot.detail)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !(item is NSNull)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingState else {
            return
        }
        onSelectionChange?(selectedID)
    }

    /// A user disclosure click expands through AppKit rather than
    /// `setExpanded`; restore the bound selection highlight here as well.
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isApplyingState else {
            return
        }
        restoreBindingSelectionIfNeeded()
    }
}

/// SwiftUI host for the shared AppKit outline presentation kit.
@MainActor
struct OutlineTreeView<ID: Hashable & Sendable>: NSViewRepresentable {
    let nodes: [OutlineNodeSnapshot<ID>]
    let selection: Binding<ID?>
    let accessibilityLabel: String
    var initiallyExpandsRoot: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator.controller
        wireSelection(controller)
        controller.setNodes(nodes, initiallyExpandsRoot: initiallyExpandsRoot)
        controller.syncSelectionFromBinding(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
        return controller.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let controller = context.coordinator.controller
        wireSelection(controller)
        controller.setNodes(nodes, initiallyExpandsRoot: initiallyExpandsRoot)
        controller.syncSelectionFromBinding(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
    }

    private func wireSelection(_ controller: OutlineTreeController<ID>) {
        let binding = selection
        controller.onSelectionChange = { newValue in
            if binding.wrappedValue != newValue {
                binding.wrappedValue = newValue
            }
        }
    }

    @MainActor
    final class Coordinator {
        let controller = OutlineTreeController<ID>()
    }
}
