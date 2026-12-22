import ChidoriDomain

/// Use case: choose the explicit index scope to start indexing (decision 0015).
///
/// Loads the catalog's single root and known folders, lets the pure domain
/// resolve the selected scope into legal `indexing` transitions, then applies
/// the plan atomically through `CatalogWriter`. Unselected folders are never
/// part of the plan and keep their state.
///
/// The user's own jobs go first, so a queued or paused automatic job is deleted
/// to make room. Its folders stay chosen and are queued again later. Should
/// queuing fail right after that, nothing else is lost.
public struct ChooseIndexScope: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Resolves and applies `scope`, returning the resulting plan.
    /// - Throws: `CatalogError.rootFolderNotFound` when no root exists,
    ///   `CatalogError.folderNotFound` for an unknown selected folder, or
    ///   storage errors from the adapter.
    public func execute(_ scope: IndexScope) throws -> IndexScopePlan {
        try queue(scope, evenIfNothingChanges: true) { try scope.plan(rootID: $0, folders: $1) }
    }

    /// Queues a job that only indexes the folders in `scope` still needing work.
    ///
    /// Already indexed and indexing folders stay untouched. Returns nil without
    /// queueing when every known folder in it is already indexed or indexing.
    public func executeRemaining(_ scope: IndexScope = .everything) throws -> IndexScopePlan? {
        try queueRemaining(of: scope)
    }

    /// Queues the folders that couldn't be read, and what was skipped inside
    /// them. Returns nil without queueing when no folder failed.
    /// With `onlyFolderID`, the other failed folders keep waiting.
    public func executeFailed(onlyFolderID: Int64? = nil) throws -> IndexScopePlan? {
        let failed = try store.failedFolders()
            .filter { onlyFolderID == nil || $0.id == onlyFolderID }
        guard !failed.isEmpty else {
            return nil
        }
        return try queueRemaining(of: try .folders(failed.map(\.id)))
    }

    private func queueRemaining(of scope: IndexScope) throws -> IndexScopePlan? {
        // The scope covers every known folder in it so job completion is
        // honest, while planRemaining leaves already indexed folders untouched.
        let plan = try queue(scope, evenIfNothingChanges: false) { try scope.planRemaining(rootID: $0, folders: $1) }
        return plan.changes.isEmpty ? nil : plan
    }

    /// Plans a job and queues it.
    ///
    /// It is planned again if the folders changed in between: when an automatic
    /// job had to go, or when a folder that the user expanded turned out to have
    /// new subfolders. A scope that can't be planned deletes nothing.
    private func queue(
        _ scope: IndexScope,
        evenIfNothingChanges: Bool,
        plan makePlan: (Int64, [Folder]) throws -> IndexScopePlan
    ) throws -> IndexScopePlan {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        var folders = try store.folders()
        var plan = try makePlan(root.id, folders)
        if try writer.discardAutomaticIndexJob() {
            folders = try store.folders()
            plan = try makePlan(root.id, folders)
        }
        while evenIfNothingChanges || !plan.changes.isEmpty {
            do {
                _ = try writer.applyIndexScopePlan(plan, scope: scope)
                break
            } catch CatalogError.invalidIndexScopePlan {
                let current = try store.folders()
                guard current != folders else {
                    throw CatalogError.invalidIndexScopePlan
                }
                folders = current
                plan = try makePlan(root.id, folders)
            }
        }
        return plan
    }
}
