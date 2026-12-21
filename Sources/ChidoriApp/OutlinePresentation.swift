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
/// whose parent is missing become roots, and a cycle is omitted rather than
/// recursing forever.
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

        // A row whose parent is absent is treated as a root. Rows in a pure
        // cycle have no root, so they are omitted and the visited set prevents
        // infinite recursion.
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
        let label = detail.map { "\(title), \($0)" } ?? title
        setAccessibilityLabel(label)
    }
}

/// Owns an `NSOutlineView` and maps stable-ID snapshots to its data source.
///
/// Keeping this controller outside the SwiftUI wrapper makes expansion,
/// selection and cell behavior testable without rendering a window.
@MainActor
final class OutlineTreeController<ID: Hashable & Sendable>: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let scrollView = NSScrollView()
    let outlineView = NSOutlineView()

    var onSelectionChange: ((ID?) -> Void)?

    private var rootBoxes: [OutlineNodeBox<ID>] = []
    private var boxesByID: [ID: OutlineNodeBox<ID>] = [:]
    private var preorderIDs: [ID] = []
    private var expandedIDs = Set<ID>()
    private var lastNodes: [OutlineNodeSnapshot<ID>]?
    private var hasAppliedInitialNodes = false
    private var isApplyingState = false

    override init() {
        super.init()
        configureViews()
    }

    private func configureViews() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
        column.resizingMask = .autoresizingMask
        column.width = 240
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowHeight = OutlinePresentationMetrics.rowHeight
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.indentationPerLevel = OutlinePresentationMetrics.indentationPerLevel
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.autoresizingMask = [.width]
        outlineView.selectionHighlightStyle = .regular
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.autosaveExpandedItems = false
        outlineView.backgroundColor = .clear
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.dataSource = self
        outlineView.delegate = self

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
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
    /// stable ID. On first load root-level nodes are expanded when requested.
    func setNodes(_ nodes: [OutlineNodeSnapshot<ID>], initiallyExpandsRoot: Bool = true) {
        if lastNodes == nodes {
            return
        }
        let previousSelection = selectedID
        let previousExpanded: Set<ID>
        if hasAppliedInitialNodes {
            recordExpandedState()
            previousExpanded = expandedIDs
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

        if let previousSelection, let box = boxesByID[previousSelection] {
            expandAncestors(of: box)
            let row = outlineView.row(forItem: box)
            if row >= 0 {
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                outlineView.scrollRowToVisible(row)
            } else {
                outlineView.deselectAll(nil)
            }
        } else {
            outlineView.deselectAll(nil)
        }
        isApplyingState = false
        lastNodes = nodes
        hasAppliedInitialNodes = true
    }

    /// Updates selection in the outline without invoking the user callback.
    func setSelection(_ id: ID?) {
        let previousState = isApplyingState
        isApplyingState = true
        defer { isApplyingState = previousState }
        guard let id, let box = boxesByID[id] else {
            if id == nil, outlineView.selectedRow >= 0 {
                outlineView.deselectAll(nil)
            }
            return
        }
        expandAncestors(of: box)
        let row = outlineView.row(forItem: box)
        guard row >= 0 else {
            return
        }
        if outlineView.selectedRow != row {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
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
        controller.setSelection(selection.wrappedValue)
        controller.outlineView.setAccessibilityLabel(accessibilityLabel)
        return controller.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let controller = context.coordinator.controller
        wireSelection(controller)
        controller.setNodes(nodes, initiallyExpandsRoot: initiallyExpandsRoot)
        controller.setSelection(selection.wrappedValue)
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
