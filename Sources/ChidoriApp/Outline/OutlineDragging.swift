import AppKit

/// How the user drags a node of a tree into another one.
struct OutlineDragging<ID> {
    /// Whether a node can have others in it. A drop on one that can't counts for the node around it.
    let holdsOthers: @MainActor (ID) -> Bool
    /// Whether the first node can go into the second one, or to the top level for nil.
    let canMove: @MainActor (ID, ID?) -> Bool
    let onMove: @MainActor (ID, ID?) -> Void
    /// Tells when a drag begins, and when it ends.
    var onDragging: @MainActor (Bool) -> Void = { _ in }
}

/// Where a dragged node goes when the user lets go of it.
struct OutlineDropTarget<ID: Hashable & Sendable> {
    /// The node that it goes into, or nil for the top level.
    let holder: OutlineNodeBox<ID>?
}

/// The drag of a node, from its beginning to its end: which one it is, and where it can go.
///
/// A class, because what `rules` calls can come back to it before the call ends.
@MainActor
final class OutlineDrag<ID: Hashable & Sendable> {
    /// Lets the user drag nodes into others, if there is any.
    var rules: OutlineDragging<ID>?
    /// The node that is being dragged, if any. The pasteboard only says that there is one, because
    /// nothing but its own tree can do anything with it.
    private var draggedID: ID?
    /// Whether the user is dragging something of this tree, also several nodes.
    private(set) var isUnderWay = false

    static var pasteboardType: NSPasteboard.PasteboardType { .init("org.chidori.outline-node") }

    /// What stands for a node on the pasteboard, or nil if none can be dragged.
    func pasteboardItem() -> NSPasteboardItem? {
        guard rules != nil else {
            return nil
        }
        let item = NSPasteboardItem()
        item.setData(Data(), forType: Self.pasteboardType)
        return item
    }

    /// Several nodes at once can't go anywhere.
    func begin(with boxes: [OutlineNodeBox<ID>]) {
        draggedID = boxes.count == 1 ? boxes.first?.id : nil
        isUnderWay = true
        rules?.onDragging(true)
    }

    /// Also when the list goes away meanwhile.
    func end() {
        draggedID = nil
        isUnderWay = false
        rules?.onDragging(false)
    }

    /// Where the dragged node would go from here, or nil if it can't.
    ///
    /// - Parameter box: The one under the pointer, or around the place between two rows. Nil for the top level.
    func target(at box: OutlineNodeBox<ID>?) -> OutlineDropTarget<ID>? {
        let holder = holder(at: box)
        guard let rules, let draggedID, rules.canMove(draggedID, holder?.id) else {
            return nil
        }
        return OutlineDropTarget(holder: holder)
    }

    /// Moves the dragged node. Only after `target` agreed.
    ///
    /// - Returns: Whether there was one.
    func drop(at box: OutlineNodeBox<ID>?) -> Bool {
        guard let rules, let draggedID else {
            return false
        }
        rules.onMove(draggedID, holder(at: box)?.id)
        return true
    }

    private func holder(at box: OutlineNodeBox<ID>?) -> OutlineNodeBox<ID>? {
        var holder = box
        while let box = holder, rules?.holdsOthers(box.id) == false {
            holder = box.parent
        }
        return holder
    }
}
