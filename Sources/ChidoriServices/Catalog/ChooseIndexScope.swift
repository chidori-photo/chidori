import ChidoriDomain

/// Use case: choose the explicit index scope to start indexing (decision 0015).
///
/// Loads the catalog's single root and known folders, lets the pure domain
/// resolve the selected scope into legal `indexing` transitions, then applies
/// the plan atomically through `CatalogWriter`. Unselected folders are never
/// part of the plan and keep their state.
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
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        let folders = try store.folders()
        let plan = try scope.plan(rootID: root.id, folders: folders)
        _ = try writer.applyIndexScopePlan(plan, scope: scope)
        return plan
    }

    /// Stub: failed folders can't be retried yet.
    public func executeFailed() throws -> IndexScopePlan? {
        nil
    }

    /// Queues a whole-root job that only indexes folders still needing work.
    ///
    /// Already indexed and indexing folders stay untouched. Returns nil without
    /// queueing when every known folder is already indexed or indexing.
    public func executeRemaining() throws -> IndexScopePlan? {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        let folders = try store.folders()
        // The whole-root scope covers every known folder so job completion is
        // honest, while planRemaining leaves already indexed folders untouched.
        let plan = try IndexScope.everything.planRemaining(rootID: root.id, folders: folders)
        guard !plan.changes.isEmpty else {
            return nil
        }
        _ = try writer.applyIndexScopePlan(plan, scope: .everything)
        return plan
    }
}
