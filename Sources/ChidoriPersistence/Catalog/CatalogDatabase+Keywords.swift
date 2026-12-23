import ChidoriDomain
import ChidoriServices

/// Keywords and which items have them (decision 0021). Not implemented yet.
extension CatalogDatabase: KeywordCatalog {
    static let keywordCountsSQL = "SELECT 1"

    public func keywordTree() throws -> KeywordTree {
        throw CatalogError.storageFailure
    }

    public func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> [Int64: Int] {
        throw CatalogError.storageFailure
    }

    public func addKeywords(_ choices: [KeywordChoice], to shown: [MediaItem]) throws -> KeywordChange {
        throw CatalogError.storageFailure
    }

    public func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        throw CatalogError.storageFailure
    }
}
