import ChidoriDomain
import ChidoriServices

/// Saving and reading smart collections.
extension CatalogDatabase: SmartCollectionCatalog {
    public func smartCollections() throws -> [CollectionReference] { throw CatalogError.storageFailure }
    public func smartCollection(id: Int64) throws -> SmartCollection { throw CatalogError.storageFailure }
    public func createSmartCollection(named name: CollectionName, rules: RuleTree) throws -> SmartCollection {
        throw CatalogError.storageFailure
    }
    public func renameSmartCollection(_ id: Int64, to name: CollectionName) throws { throw CatalogError.storageFailure }
    public func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws { throw CatalogError.storageFailure }
    public func deleteSmartCollection(_ id: Int64) throws { throw CatalogError.storageFailure }
}
