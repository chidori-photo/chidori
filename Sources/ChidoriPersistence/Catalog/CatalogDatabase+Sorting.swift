import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder sort reads and random-key reshuffle writes for `CatalogDatabase`.
extension CatalogDatabase {
    public func applyRandomKeys(folderID: Int64, assignments: [RandomKeyAssignment]) throws {
        throw CatalogError.storageFailure
    }
}
