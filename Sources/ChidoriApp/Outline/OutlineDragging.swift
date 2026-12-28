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
