import AppKit

/// Which nodes of a tree are open, and which of them still wait for a row.
///
/// What a new view for the same tree has to know is in `memory`. The rest is only about this view.
///
/// A class, because AppKit reports each node that `openWaiting` opens before that is done.
@MainActor
final class OutlineOpenNodes<ID: Hashable & Sendable> {
    /// It is kept current from what AppKit reports, because asking about tens of thousands of rows on
    /// every update is slow.
    private let memory: OutlineMemory<ID>
    /// The open nodes that AppKit doesn't know about, after a reload or because they have no children.
    /// They open as soon as they can. AppKit itself takes care of all others inside a node that is
    /// closed.
    private var waitingIDs = Set<ID>()
    /// Whether nodes are being opened that waited for it, which isn't the user's doing.
    private(set) var isOpeningWaiting = false

    init(memory: OutlineMemory<ID>) {
        self.memory = memory
    }

    /// Whether it is open, also inside a closed one or without children.
    func contains(_ id: ID) -> Bool { memory.expandedIDs.contains(id) }

    /// Begins with these open, unless an earlier view of this tree left it otherwise.
    func begin(with ids: some Sequence<ID>) {
        if !memory.isInUse {
            memory.expandedIDs = Set(ids)
        }
    }

    /// AppKit knows nothing any more after a reload. What isn't in the tree is forgotten.
    func reset(keeping ids: some Sequence<ID>) {
        memory.expandedIDs.formIntersection(ids)
        waitingIDs = memory.expandedIDs
    }

    func didOpen(_ id: ID) {
        memory.expandedIDs.insert(id)
        waitingIDs.remove(id)
    }

    /// The user closed it, or it is gone.
    func remove(_ id: ID) {
        memory.expandedIDs.remove(id)
        waitingIDs.remove(id)
    }

    /// It counts as open, but can't be before it has children.
    func wait(for id: ID) {
        memory.expandedIDs.insert(id)
        waitingIDs.insert(id)
    }

    /// Opens the boxes that wait for it and have a row, and then those inside
    /// them. AppKit can only expand rows that are there already, so what is
    /// inside a closed box waits for `outlineViewItemDidExpand`.
    func openWaiting(_ boxes: [OutlineNodeBox<ID>], in outlineView: NSOutlineView) {
        // `expandItem` calls `outlineViewItemDidExpand`, which calls this again.
        // Expanding thousands of boxes inside one another is much slower than
        // one after another.
        guard !isOpeningWaiting, !waitingIDs.isEmpty else {
            return
        }
        isOpeningWaiting = true
        defer { isOpeningWaiting = false }
        func isWaiting(_ box: OutlineNodeBox<ID>) -> Bool {
            waitingIDs.contains(box.id) && !box.children.isEmpty
        }
        // Reversed, because `popLast` takes from the end: AppKit is also much
        // faster when the rows appear from top to bottom.
        var next = Array(
            boxes.filter { isWaiting($0) && outlineView.row(forItem: $0) >= 0 }.reversed()
        )
        while let box = next.popLast() {
            outlineView.expandItem(box)
            next += box.children.reversed().filter(isWaiting)
        }
    }

    /// Opens everything that a box is in, from the outside.
    func openWay(to box: OutlineNodeBox<ID>, in outlineView: NSOutlineView) {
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
}
