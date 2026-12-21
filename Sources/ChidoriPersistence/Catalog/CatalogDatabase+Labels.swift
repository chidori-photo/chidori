import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder and media item color-label writes for `CatalogDatabase`.
extension CatalogDatabase {
    public func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder {
        throw CatalogError.storageFailure
    }

    public func setMediaItemColorLabels(ids: [Int64], label: Label?) throws -> [MediaItem] {
        throw CatalogError.storageFailure
    }
}
