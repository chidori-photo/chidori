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

    func setMediaItemColorLabels(ids: [Int64], label: Label?) throws -> [MediaItem] {
        let uniqueIDs = Array(Set(ids)).sorted()
        guard !uniqueIDs.isEmpty else {
            return []
        }
        var updated = storedMediaItems
        var results: [MediaItem] = []
        results.reserveCapacity(uniqueIDs.count)
        for id in uniqueIDs {
            guard let existing = updated[id] else {
                throw CatalogError.mediaItemNotFound(id)
            }
            let labeled = existing.withColorLabel(label)
            updated[id] = labeled
            results.append(labeled)
        }
        storedMediaItems = updated
        return results
    }
}
