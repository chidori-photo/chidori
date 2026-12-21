import AppKit

/// One presentation node in a shared outline tree.
struct OutlineNodeSnapshot<ID: Hashable>: Equatable {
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

    var accessibilityLabel: String {
        ""
    }
}

/// Flat parent-linked row input used to build outline nodes.
struct OutlineFlatRow<ID: Hashable>: Equatable {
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
        []
    }
}

@MainActor
final class OutlineRowCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OutlineRowCell")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    var titleText: String {
        ""
    }

    var detailText: String? {
        nil
    }

    func configure(title: String, detail: String?) {
    }
}

@MainActor
final class OutlineTreeController<ID: Hashable>: NSObject {
    let scrollView = NSScrollView()
    let outlineView = NSOutlineView()
    var onSelectionChange: ((ID?) -> Void)?

    var selectedID: ID? {
        nil
    }

    var visibleRowCount: Int {
        0
    }

    func setNodes(_ nodes: [OutlineNodeSnapshot<ID>], initiallyExpandsRoot: Bool = true) {
    }

    func setSelection(_ id: ID?) {
    }

    func setExpanded(_ expanded: Bool, for id: ID) {
    }

    func isExpanded(_ id: ID) -> Bool {
        false
    }

    func row(for id: ID) -> Int? {
        nil
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
    }
}
