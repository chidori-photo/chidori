import ChidoriDomain

/// Use case: report catalog indexing coverage and the active index job.
///
/// The query requires an existing root folder. The store reads all of it at one
/// moment, so the counts and the active job (queued, running or interrupted)
/// belong together and callers can show partial coverage honestly.
public struct GetIndexCoverage: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    /// Returns the current coverage summary.
    /// - Throws: `CatalogError.rootFolderNotFound` when no root exists,
    ///   `CatalogError.invalidStoredData` when what is stored can't be a coverage,
    ///   such as an active job of another root, or a storage error from the adapter.
    public func execute() throws -> IndexCoverage {
        let coverage: IndexCoverage?
        do {
            coverage = try store.indexCoverage()
        } catch CatalogError.invalidIndexCoverage {
            throw CatalogError.invalidStoredData
        }
        guard let coverage else {
            throw CatalogError.rootFolderNotFound
        }
        return coverage
    }
}
