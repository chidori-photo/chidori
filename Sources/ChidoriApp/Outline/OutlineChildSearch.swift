/// Looks for the children of nodes that the user opened, such as on the NAS.
@MainActor
final class OutlineChildSearch<ID: Hashable & Sendable> {
    /// Each stays until it ends, also if the user closes the node meanwhile, so
    /// that opening it again doesn't start a second one.
    private var tasks: [ID: Task<Void, Never>] = [:]
    /// The nodes the user opened since the main thread was last idle.
    private var justOpenedIDs = Set<ID>()

    func isRunning(for id: ID) -> Bool { tasks[id] != nil }

    /// Looks for the children of a node that the user opened, unless it is already
    /// looking for them.
    ///
    /// Only the outermost node counts: AppKit also expands what was expanded
    /// inside it before, and everything inside it after an Option-click. Asking
    /// for all of those could read thousands of folders.
    ///
    /// - Parameters:
    ///   - find: Returns false if that failed.
    ///   - onEnd: Gets what `find` returned, unless nobody waits for it any more.
    /// - Returns: Whether a search began.
    func begin(
        for box: OutlineNodeBox<ID>, find: @escaping (ID) async -> Bool, onEnd: @escaping (Bool) -> Void
    ) -> Bool {
        if justOpenedIDs.isEmpty {
            // Runs once AppKit is done with the click.
            Task { justOpenedIDs.removeAll() }
        }
        let isOutermost = !isInsideJustOpened(box)
        justOpenedIDs.insert(box.id)
        guard isOutermost, tasks[box.id] == nil else {
            return false
        }
        let id = box.id
        tasks[id] = Task { [weak self] in
            let succeeded = await find(id)
            // The node is gone, or the tree is no longer shown.
            guard !Task.isCancelled, let self else {
                return
            }
            tasks[id] = nil
            onEnd(succeeded)
        }
        return true
    }

    /// Whether the user has opened something around it with the same click.
    func isInsideJustOpened(_ box: OutlineNodeBox<ID>) -> Bool {
        var ancestor = box.parent
        while let current = ancestor {
            guard !justOpenedIDs.contains(current.id) else {
                return true
            }
            ancestor = current.parent
        }
        return false
    }

    /// Gives up, because the node is gone.
    func cancel(for id: ID) {
        tasks.removeValue(forKey: id)?.cancel()
    }

    /// Gives up on everything it is still looking for.
    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }
}
