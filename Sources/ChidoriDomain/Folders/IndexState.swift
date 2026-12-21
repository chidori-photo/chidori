/// Coverage state recorded for every folder (decision 0015 / domain invariant D19).
///
/// Volume online/offline is separate. Legal transitions are:
/// - `notIndexed` -> `indexing`
/// - `indexing` -> `indexed` (completed) or `stale` (interrupted, partial results)
/// - `indexed` -> `indexing` (rescan) or `stale` (external changes)
/// - `stale` -> `indexing` (resume/reindex)
public enum IndexState: String, CaseIterable, Hashable, Sendable {
    case notIndexed
    case indexing
    case indexed
    case stale

    /// Whether moving directly from `self` to `next` is a legal transition.
    public func canTransition(to next: IndexState) -> Bool {
        switch (self, next) {
        case (.notIndexed, .indexing),
             (.indexing, .indexed), (.indexing, .stale),
             (.indexed, .indexing), (.indexed, .stale),
             (.stale, .indexing):
            return true
        default:
            return false
        }
    }

    /// Applies `next` only when the transition is legal.
    /// - Returns: `true` if the state changed, `false` if it was refused.
    @discardableResult
    public mutating func transition(to next: IndexState) -> Bool {
        guard canTransition(to: next) else {
            return false
        }
        self = next
        return true
    }
}
