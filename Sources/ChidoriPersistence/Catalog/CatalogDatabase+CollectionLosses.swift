import ChidoriDomain
import ChidoriServices

extension CatalogDatabase: CollectionLossCatalog {
    public func collectionLosses(of changes: [FolderPathChange]) async throws -> CollectionLosses {
        CollectionLosses()
    }
}
