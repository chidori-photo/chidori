import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog {
    func applyRandomKeys(folderID: Int64, assignments: [RandomKeyAssignment]) throws {
        throw CatalogError.storageFailure
    }
}
