import ChidoriDomain

// Stub entry point for GetIndexCoverage; implementation follows failing tests.

/// Use case: report catalog indexing coverage and the active job.
public struct GetIndexCoverage: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute() throws -> IndexCoverage {
        throw CatalogError.storageFailure
    }
}
