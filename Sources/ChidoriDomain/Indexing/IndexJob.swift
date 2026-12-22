/// Lifecycle status of a persisted index job (domain invariant D19).
///
/// Jobs are queued when an explicit scope is chosen, run while folders are
/// indexed, can be interrupted (including crash recovery) with partial results,
/// and resume from `interrupted`. Legal transitions are:
/// - `queued -> running`
/// - `running -> interrupted`
/// - `running -> completed`
/// - `interrupted -> running` (resume)
///
/// Abandoning a job isn't a transition: it deletes the job.
public enum IndexJobStatus: String, CaseIterable, Hashable, Sendable {
    case queued
    case running
    case interrupted
    case completed

    /// Whether moving directly from `self` to `next` is a legal transition.
    public func canTransition(to next: IndexJobStatus) -> Bool {
        switch (self, next) {
        case (.queued, .running),
             (.running, .interrupted), (.running, .completed),
             (.interrupted, .running):
            return true
        default:
            return false
        }
    }

    /// Whether a job with this status can be abandoned. A running job must be
    /// interrupted first.
    public var canBeAbandoned: Bool {
        self == .queued || self == .interrupted
    }

    /// Applies `next` only when the transition is legal.
    /// - Returns: `true` if the state changed, `false` if it was refused.
    @discardableResult
    public mutating func transition(to next: IndexJobStatus) -> Bool {
        guard canTransition(to: next) else {
            return false
        }
        self = next
        return true
    }
}

/// A persisted, resumable indexing job over an explicit index scope.
///
/// The scope records either the whole root or the selected folders whose
/// descendants are in scope. Only one job may be active (queued, running or
/// interrupted) at a time. Completed jobs remain in history; abandoned ones are
/// deleted.
public struct IndexJob: Hashable, Sendable {
    public let id: Int64
    public let rootID: Int64
    public let scope: IndexScope
    public private(set) var status: IndexJobStatus
    /// Whether chidori queued the job by itself, for new folders inside chosen
    /// ones. It works like any other, but the user's own jobs replace it.
    public let isAutomatic: Bool

    public init(
        id: Int64,
        rootID: Int64,
        scope: IndexScope,
        status: IndexJobStatus,
        isAutomatic: Bool = false
    ) {
        self.id = id
        self.rootID = rootID
        self.scope = scope
        self.status = status
        self.isAutomatic = isAutomatic
    }

    /// Whether a job of the user's may take this one's place.
    public var canBeReplaced: Bool {
        false
    }

    /// Applies a legal job-status transition.
    /// - Throws: `CatalogError.invalidIndexJobTransition` when the transition is
    ///   not allowed, leaving `status` unchanged.
    public mutating func transitionStatus(to next: IndexJobStatus) throws {
        guard status.canTransition(to: next) else {
            throw CatalogError.invalidIndexJobTransition(from: status, to: next)
        }
        status = next
    }
}
