import ChidoriDomain

/// Use cases for the smart collections in the sidebar (decision 0023).
public struct SmartCollections: Sendable {
    private let catalog: any SmartCollectionCatalog
    private let writer: any CatalogWriter

    public init(catalog: any SmartCollectionCatalog, writer: any CatalogWriter) {
        self.catalog = catalog
        self.writer = writer
    }

    /// All collection folders and smart collections, as they are inside each other.
    public func tree() throws -> CollectionTree {
        try catalog.collectionTree()
    }

    /// Saves a new smart collection at the top level.
    ///
    /// Throws `CatalogError.keywordNotFound` or `folderNotFound` if its rules name something that
    /// is gone, and `collectionNameTaken`.
    public func save(_ rules: RuleTree, as name: CollectionName) throws -> SmartCollection {
        try writer.createSmartCollection(named: name, rules: rules)
    }

    /// Deletes a smart collection, but none of its photos. Throws
    /// `CatalogError.smartCollectionInUse` while the rules of others name it.
    public func delete(_ id: Int64) throws {
        try writer.deleteSmartCollection(id)
    }
}
