import AppKit

/// The rows of a tree as AppKit gets them: which box is in which, and which one has which ID.
///
/// A class, because AppKit reads it while `apply` changes it.
@MainActor
final class OutlineBoxes<ID: Hashable & Sendable> {
    private(set) var roots: [OutlineNodeBox<ID>] = []
    private var byID: [ID: OutlineNodeBox<ID>] = [:]

    subscript(id: ID) -> OutlineNodeBox<ID>? { byID[id] }

    var ids: some Collection<ID> { byID.keys }

    /// What is in one of AppKit's items, or at the top level for nil.
    func children(ofItem item: Any?) -> [OutlineNodeBox<ID>] {
        guard let item else {
            return roots
        }
        return (item as? OutlineNodeBox<ID>)?.children ?? []
    }

    /// Makes new boxes for all nodes. AppKit has to reload everything then.
    func replaceAll(with nodes: [OutlineNodeSnapshot<ID>]) {
        roots = nodes.map { OutlineNodeBox(node: $0) }
        byID.removeAll(keepingCapacity: true)
        roots.forEach(register)
    }

    /// What to change so that the boxes, which show `oldNodes`, show `nodes`. Nil if a node moved.
    func update(from oldNodes: [OutlineNodeSnapshot<ID>], to nodes: [OutlineNodeSnapshot<ID>]) -> OutlineUpdate<ID>? {
        OutlineUpdate(of: roots, from: oldNodes, to: nodes, boxesByID: byID)
    }

    /// Changes what is in one box, here and in AppKit's list.
    ///
    /// - Parameter onRemove: Gets each node that is gone, also those inside others.
    func apply(
        _ change: OutlineUpdate<ID>.ChildChange, to outlineView: NSOutlineView, onRemove: (ID) -> Void
    ) {
        // AppKit reads the new children while it inserts them, so the boxes have
        // to change right before each call.
        var children = change.parent?.children ?? roots
        func save() {
            if let parent = change.parent {
                parent.children = children
            } else {
                roots = children
            }
        }
        if !change.removed.isEmpty {
            for index in change.removed {
                forget(children[index], onRemove)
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
        byID[box.id] = box
        box.children.forEach(register)
    }

    private func forget(_ box: OutlineNodeBox<ID>, _ onRemove: (ID) -> Void) {
        byID[box.id] = nil
        onRemove(box.id)
        for child in box.children {
            forget(child, onRemove)
        }
    }
}
