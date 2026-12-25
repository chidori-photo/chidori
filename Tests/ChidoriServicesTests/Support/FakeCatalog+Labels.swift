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
        for shown in shown {
            guard let existing = storedMediaItems[shown.id] else {
                throw CatalogError.mediaItemNotFound(shown.id)
            }
            guard existing.isStillInPlace(shown) else {
                throw CatalogError.mediaItemMoved(shown.id)
            }
            let isGiven = label != nil && existing.colorLabel != label && !existing.isMissing
            let labeled = existing.withColorLabel(label)
                .withUnreadChange(isGiven ? lastUnreadChange + 1 : existing.unreadChange)
            updated[shown.id] = labeled
            results.append(labeled)
            if existing.colorLabel != label {
                photos.append(.init(itemID: existing.id, fileSize: existing.fileSize, modifiedAt: existing.modifiedAt,
                                    before: existing.colorLabel, after: label))
            }
        }
        if let label {
            noteGiven(photos.compactMap { storedMediaItems[$0.itemID] }) { $1.give(label, replacing: $0.colorLabel) }
        }
        storedMediaItems = updated
        return (results, ColorLabelChange(photos: photos, matchCount: matches.count))
    }
}
