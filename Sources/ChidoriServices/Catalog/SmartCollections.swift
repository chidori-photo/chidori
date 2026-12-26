import ChidoriDomain

/// Use cases for the smart collections in the sidebar (decision 0023). Not done yet.
public struct SmartCollections: Sendable {
    public init(catalog: any SmartCollectionCatalog, writer: any CatalogWriter) {}

    public func tree() throws -> CollectionTree { throw CatalogError.storageFailure }
    public func save(_ rules: RuleTree, as name: CollectionName) throws -> SmartCollection {
        throw CatalogError.storageFailure
    }
    public func delete(_ id: Int64) throws { throw CatalogError.storageFailure }
}
