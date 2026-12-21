import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog {
    func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder {
        throw CatalogError.storageFailure
    }

    func setMediaItemColorLabels(ids: [Int64], label: Label?) throws -> [MediaItem] {
        throw CatalogError.storageFailure
    }
}
