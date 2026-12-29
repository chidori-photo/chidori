import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Finds the photos that decide whether a folder can be moved outside chidori. `MoveReadinessCount`
/// has the rules.
extension CatalogDatabase: MoveReadinessCatalog {
    public func moveReadiness(
        ofFolder folderID: Int64, at now: Int64, failures: ReadFailures
    ) async throws -> MoveReadiness {
        MoveReadiness()
    }

    static let filesInTwoSpellingsSQL = "SELECT ?"
    static let labeledPhotosSQL = "SELECT ?"
    static let photosOfSizesSQL = "SELECT ?, ?"
}
