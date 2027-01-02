import ChidoriDomain

/// Use case: which smart collections find fewer photos because folders have new names.
public struct FindLosingCollections: Sendable {
    private let catalog: any CollectionLossCatalog

    public init(catalog: any CollectionLossCatalog) {
        self.catalog = catalog
    }

    /// `@concurrent` runs it off the main thread, whoever calls it.
    @concurrent
    public func execute(_ changes: [FolderPathChange]) async throws -> CollectionLosses {
        try await catalog.collectionLosses(of: changes)
    }
}
