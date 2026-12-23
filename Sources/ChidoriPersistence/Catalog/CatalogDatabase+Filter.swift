import GRDB
import ChidoriDomain
import ChidoriServices

/// Finding the items of the open view that match a filter (decision 0021, section 9).
extension CatalogDatabase: FilterCatalog {
    public func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        throw CatalogError.storageFailure
    }

    static func matchingItemIDs(
        _ filter: MediaFilter, in population: Population
    ) -> (sql: String, arguments: StatementArguments) {
        ("SELECT 1", [])
    }
}
