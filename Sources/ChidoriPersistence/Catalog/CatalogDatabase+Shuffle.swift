import GRDB
import ChidoriDomain
import ChidoriServices

/// Reading populations for the shuffle, and the seeds of reshuffled folders. Not
/// implemented yet.
extension CatalogDatabase: ShuffleCatalog {
    public func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationInput {
        throw CatalogError.storageFailure
    }

    public func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationItemIDs {
        throw CatalogError.storageFailure
    }

    public func shuffleSeed(ofFolder folderID: Int64) throws -> ShuffleSeed? {
        throw CatalogError.storageFailure
    }

    public func setShuffleSeed(_ seed: ShuffleSeed, ofFolder folderID: Int64) throws {
        throw CatalogError.storageFailure
    }

    static func populationSQL(groupedBy grouping: ShuffleGrouping?) -> String { allItemIDsSQL }
    static let allItemIDsSQL = "SELECT id FROM media_items WHERE ?1 AND ?2"
    static let newerItemIDsSQL = "SELECT id FROM media_items WHERE ?1 AND ?2 AND ?3"
    static let folderLinksSQL = "SELECT id FROM folders WHERE ?1 AND ?2"
}
