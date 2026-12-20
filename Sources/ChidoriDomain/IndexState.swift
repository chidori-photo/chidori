// Stub entry point for folder index state; implementation follows the failing tests.

public enum IndexState: String, CaseIterable, Hashable, Sendable {
    case notIndexed
    case indexing
    case indexed
    case stale

    /// Refuses every transition until the implementation lands.
    public func canTransition(to next: IndexState) -> Bool {
        false
    }

    @discardableResult
    public mutating func transition(to next: IndexState) -> Bool {
        false
    }
}
