import Foundation

/// What to change in a tree of boxes so that it shows new nodes.
///
/// Finding it changes nothing, so the controller can still reload everything if
/// a node moved.
struct OutlineUpdate<ID: Hashable & Sendable> {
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
                || oldNode.mayHaveChildren != node.mayHaveChildren || oldNode.symbolName != node.symbolName {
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
