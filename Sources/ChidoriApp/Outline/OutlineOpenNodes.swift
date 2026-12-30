import AppKit

/// Which nodes of a tree are open, and which of them still wait for a row.
///
/// What the next view of the same tree has to know is in `memory`. The rest is only about this view.
///
/// A class, because AppKit reports each node that `openWaiting` opens before that is done.
@MainActor
final class OutlineOpenNodes<ID: Hashable & Sendable> {
    /// It is kept current from what AppKit reports, because asking about tens of thousands of rows on
    /// every update is slow.
    private let memory: OutlineMemory<ID>
    /// The open nodes that AppKit doesn't know about: after a reload, because they have no children, or
    /// because they aren't in the tree now. They open as soon as they can. AppKit itself takes care of all
    /// others inside a node that is closed.
    private var waitingIDs = Set<ID>()
    /// Whether nodes are being opened that waited for it, which isn't the user's doing.
    private(set) var isOpeningWaiting = false
    /// Whether everything is open, because the tree has only what the user looks for. The memory isn't
    /// about that. Everything has to be loaded again when it changes.
    var opensAll = false

    init(memory: OutlineMemory<ID>) {
        self.memory = memory
    }

    /// Whether it is open, also inside a closed one or without children.
    func contains(_ id: ID) -> Bool { opensAll || memory.openIDs.contains(id) }

    /// AppKit knows nothing any more after a reload.
    func reset() {
        waitingIDs = opensAll ? [] : memory.openIDs
    }

    /// - Parameter forNow: Whether it may close again by itself. `keep` says that it doesn't.
    func didOpen(_ id: ID, forNow: Bool = false) {
        guard !opensAll else {
            return
        }
        memory.setOpen(id, forNow: forNow)
        waitingIDs.remove(id)
    }

    /// What was opened for the time being stays open, unless it was closed meanwhile.
    func keep(_ id: ID) {
        if !opensAll, contains(id) { memory.setOpen(id) }
    }

    func didClose(_ id: ID) {
        guard !opensAll else {
            return
        }
        memory.setClosed(id)
        waitingIDs.remove(id)
    }

    /// It counts as open, but can't be before it has children.
    func wait(for id: ID) {
        guard !opensAll else {
            return
        }
        memory.setOpen(id)
        waitingIDs.insert(id)
    }

    /// It is no longer in the tree. If it comes back, as a folder that was missing does, it is as before.
    func didLeave(_ id: ID) {
        if !opensAll, contains(id) { waitingIDs.insert(id) }
    }

    /// Opens the boxes that wait for it and have a row, and then those inside them. AppKit can only
    /// expand rows that are there already, so what is inside a closed box waits for
    /// `outlineViewItemDidExpand`.
    ///
    /// One call for a box with everything inside it is several times as fast as one for each. AppKit asks
    /// `shouldExpandItem` about each, which has to answer with `opensNow`.
    func openWaiting(_ boxes: [OutlineNodeBox<ID>], in outlineView: NSOutlineView) {
        // `expandItem` calls `outlineViewItemDidExpand`, which calls this again.
        guard !isOpeningWaiting, opensAll || !waitingIDs.isEmpty else {
            return
        }
        isOpeningWaiting = true
        defer { isOpeningWaiting = false }
        for box in boxes
        where (opensAll || waitingIDs.contains(box.id)) && opensNow(box) && outlineView.row(forItem: box) >= 0 {
            outlineView.expandItem(box, expandChildren: true)
        }
    }

    /// Whether it is one of those that `openWaiting` opens.
    func opensNow(_ box: OutlineNodeBox<ID>) -> Bool { contains(box.id) && !box.children.isEmpty }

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
