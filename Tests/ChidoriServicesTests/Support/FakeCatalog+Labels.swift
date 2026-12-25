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

    func setMediaItemColorLabels(
        _ shown: [MediaItem], label: Label?
    ) throws -> (items: [MediaItem], change: ColorLabelChange) {
        var photos: [ColorLabelChange.Photo] = []
        var updated = storedMediaItems
        var results: [MediaItem] = []
        var given: [(MediaItem, Label)] = []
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
            if existing.colorLabel != label {
                if let label { given.append((existing, label)) }
                photos.append(.init(itemID: existing.id, fileSize: existing.fileSize, modifiedAt: existing.modifiedAt,
                                    before: existing.colorLabel, after: label))
            }
        }
        storedMediaItems = updated
        for (item, label) in given { dueReads.give(item, label: label) }
        return (results, ColorLabelChange(photos: photos, matchCount: matches.count))
    }
}
