import GRDB
import ChidoriDomain
import ChidoriServices

/// Counting the photos and videos of all folders at once.
extension CatalogDatabase: PhotoCountCatalog {
    public func photoCounts() async throws -> [PhotoCount] {
        []
    }

    static let photoCountsSQL = "SELECT id FROM folders"
}
