import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog {
    func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder {
        guard var folder = storedFolders[folderID] else {
            throw CatalogError.folderNotFound(folderID)
        }
        folder.setColorLabel(label)
        storedFolders[folderID] = folder
        return folder
    }

    func setMediaItemColorLabels(_ shown: [MediaItem], label: Label?) throws -> [MediaItem] {
        var updated = storedMediaItems
        var results: [MediaItem] = []
        for shown in shown {
            guard let existing = storedMediaItems[shown.id] else {
                throw CatalogError.mediaItemNotFound(shown.id)
            }
            guard existing.isStillInPlace(shown) else {
                throw CatalogError.mediaItemMoved(shown.id)
            }
            let labeled = existing.withColorLabel(label)
            updated[shown.id] = labeled
            results.append(labeled)
        }
        storedMediaItems = updated
        return results
    }
}
