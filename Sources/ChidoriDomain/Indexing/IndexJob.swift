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
    ) throws {
        // Only the user can choose to index everything. An automatic job covers chosen
        // folders, so it can't have the whole root as its scope.
        guard !isAutomatic || !scope.isEverything else {
            throw CatalogError.invalidIndexScope
        }
        self.id = id
        self.rootID = rootID
        self.scope = scope
        self.status = status
        self.isAutomatic = isAutomatic
    }

    /// Whether a job of the user's may take this one's place.
    public var canBeReplaced: Bool {
        isAutomatic && status.canBeAbandoned
    }

    /// The folders this job covers. An automatic job leaves out folders that
    /// aren't chosen, even inside its own: the user abandoned those.
    public func coveredFolderIDs(in folders: [Folder]) throws -> Set<Int64> {
        let covered = try scope.coveredFolderIDs(rootID: rootID, folders: folders)
        guard isAutomatic else {
            return covered
        }
        return covered.intersection(folders.filter(\.isChosen).map(\.id))
    }

    /// The folders this job must index when it starts or resumes, except those
    /// that are already `indexing`. An automatic job only does what was never
    /// finished; anything else is checked by rescans.
    public func folderIDsToResume(in folders: [Folder]) throws -> Set<Int64> {
        let unfinished = try scope.folderIDsToResume(rootID: rootID, folders: folders)
        guard isAutomatic else {
            return unfinished
        }
        return unfinished.intersection(folders.filter(\.needsFirstIndexing).map(\.id))
    }

    /// Applies the stop rule to the folders this job was still indexing, and
    /// returns only the folders that changed.
    /// - Parameters:
    ///   - isAbandoned: Whether the user gave up on the job for good, so that its
    ///     unfinished folders are no longer chosen.
    ///   - hasItems: Whether the catalog has any item in a folder, by its ID.
    public func foldersAfterStopping(
        in folders: [Folder],
        isAbandoned: Bool = false,
        hasItems: (Int64) throws -> Bool
    ) throws -> [Folder] {
        let covered = try coveredFolderIDs(in: folders)
        let abandoned = isAbandoned
            ? try scope.folderIDsWithMissing(rootID: rootID, folders: folders)
            : []
        // `compactMap` leaves out the folders for which this returns nil.
        return try folders.compactMap { folder in
            var changed = folder
            if folder.indexState == .indexing, covered.contains(folder.id) {
                try changed.stopIndexing(hasItems: hasItems(folder.id))
            }
            if abandoned.contains(folder.id) {
                changed.abandonIndexing()
            }
            return changed == folder ? nil : changed
        }
    }

    /// Starts a queued job, or resumes an interrupted one.
    public mutating func start() throws {
        try transitionStatus(to: .running)
    }

    /// Interrupts the running job. `foldersAfterStopping` says what happens to its folders.
    public mutating func interrupt() throws {
        try transitionStatus(to: .interrupted)
    }

    /// Completes the running job, unless it is still indexing one of its folders. Folders that
    /// failed or are missing don't hold it up.
    /// - Parameter folders: All folders of the catalog as they are now.
    /// - Throws: `CatalogError.indexScopeIncomplete` while a folder is still `indexing`.
    public mutating func complete(in folders: [Folder]) throws {
        let covered = try coveredFolderIDs(in: folders)
        guard !folders.contains(where: { $0.indexState == .indexing && covered.contains($0.id) }) else {
            throw CatalogError.indexScopeIncomplete
        }
        try transitionStatus(to: .completed)
    }

    /// Applies a legal job-status transition.
    /// - Throws: `CatalogError.invalidIndexJobTransition` when the transition is
    ///   not allowed, leaving `status` unchanged.
    private mutating func transitionStatus(to next: IndexJobStatus) throws {
        guard status.canTransition(to: next) else {
            throw CatalogError.invalidIndexJobTransition(from: status, to: next)
        }
        status = next
    }
}
