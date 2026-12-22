import ChidoriDomain

/// Use case: report catalog indexing coverage and the active index job.
///
/// The query requires an existing root folder. Folder state counts come from
/// the store's grouped count query rather than loading every folder row, and
/// the active job (queued, running or interrupted) is included so callers can
/// show partial coverage honestly.
public struct GetIndexCoverage: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    /// Returns the current coverage summary.
    /// - Throws: `CatalogError.rootFolderNotFound` when no root exists,
    ///   `CatalogError.invalidStoredData` when the active job belongs to
    ///   another root, or a storage error from the adapter.
    public func execute() throws -> IndexCoverage {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        let counts = try store.folderIndexStateCounts()
        let activeJob = try store.activeIndexJob()
        if let activeJob, activeJob.rootID != root.id {
            throw CatalogError.invalidStoredData
        }
        return try IndexCoverage(
            rootID: root.id,
            indexedFolderCount: counts[.indexed] ?? 0,
            indexingFolderCount: counts[.indexing] ?? 0,
            staleFolderCount: counts[.stale] ?? 0,
            notIndexedFolderCount: counts[.notIndexed] ?? 0,
            activeJob: activeJob,
            failedFolders: try store.failedFolders(),
            nameConflicts: try store.nameConflicts(),
            hasMissingFolders: try store.hasMissingFolders(),
            chosenFolderCounts: try store.chosenFolderIndexStateCounts()
        )
    }
}
