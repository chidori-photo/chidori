import ChidoriDomain

/// Finding the items of a smart collection.
extension CatalogDatabase {
    static let maxNeededCollections = 100

    public func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        throw CatalogError.storageFailure
    }
}
