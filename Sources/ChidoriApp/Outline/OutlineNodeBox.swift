import Foundation

/// One row of the outline. `NSOutlineView` tells its rows apart by object
/// identity, so a row keeps its box while its folder changes.
final class OutlineNodeBox<ID: Hashable & Sendable> {
    let id: ID
    var symbolName: String
    var title: String {
        didSet { if title != oldValue { nameWidth = nil } }
    }
    /// How wide the title is, once somebody needed to know.
    var nameWidth: CGFloat?
    var mark: OutlineMark?
    var detail: OutlineDetail?
    /// Whether it can be expanded although it has no children yet.
    var mayHaveChildren: Bool
    // `weak`, because parents already own their children.
    weak var parent: OutlineNodeBox<ID>?
    var children: [OutlineNodeBox<ID>] = []

    init(node: OutlineNodeSnapshot<ID>, parent: OutlineNodeBox<ID>? = nil) {
        id = node.id
        symbolName = node.symbolName
        title = node.title
        mark = node.mark
        detail = node.detail
        mayHaveChildren = node.mayHaveChildren
        self.parent = parent
        children = node.children.map { OutlineNodeBox(node: $0, parent: self) }
    }

    /// Whether it has a disclosure triangle.
    var isExpandable: Bool { mayHaveChildren || !children.isEmpty }

    /// The node that it stands for.
    var snapshot: OutlineNodeSnapshot<ID> {
        OutlineNodeSnapshot(
            id: id, symbolName: symbolName, title: title, mark: mark, detail: detail,
            mayHaveChildren: mayHaveChildren, children: children.map(\.snapshot))
    }

    /// Takes over everything from the node except its children.
    func update(from node: OutlineNodeSnapshot<ID>) {
        symbolName = node.symbolName
        title = node.title
        mark = node.mark
        detail = node.detail
        mayHaveChildren = node.mayHaveChildren
    }
}
