// Stub entry points for the persisted index job queue; implementation follows tests.

/// Lifecycle status of a persisted index job.
public enum IndexJobStatus: String, CaseIterable, Hashable, Sendable {
    case queued
    case running
    case interrupted
    case completed

    /// Whether moving directly from `self` to `next` is a legal transition.
    public func canTransition(to next: IndexJobStatus) -> Bool {
        false
    }

    /// Applies `next` only when the transition is legal.
    @discardableResult
    public mutating func transition(to next: IndexJobStatus) -> Bool {
        false
    }
}

/// A persisted, resumable indexing job over an explicit index scope.
public struct IndexJob: Hashable, Sendable {
    public let id: Int64
    public let rootID: Int64
    public let scope: IndexScope
    public private(set) var status: IndexJobStatus

    public init(id: Int64, rootID: Int64, scope: IndexScope, status: IndexJobStatus) {
        self.id = id
        self.rootID = rootID
        self.scope = scope
        self.status = status
    }

    /// Applies a legal job-status transition.
    public mutating func transitionStatus(to next: IndexJobStatus) throws {
        throw CatalogError.storageFailure
    }
}
