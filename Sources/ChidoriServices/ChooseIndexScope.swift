// Stub entry point for the ChooseIndexScope use case; implementation follows tests.

import ChidoriDomain

/// Use case: choose the explicit index scope to start indexing.
public struct ChooseIndexScope: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Resolves and applies `scope`, returning the resulting plan.
    public func execute(_ scope: IndexScope) throws -> IndexScopePlan {
        throw CatalogError.storageFailure
    }
}
