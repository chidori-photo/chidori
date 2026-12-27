import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

extension FakeCatalog: LabelNameCatalog {
    func labelNames() throws -> LabelNames { storedLabelNames }

    func setLabelName(_ name: LabelName?, for label: Label) throws -> LabelNames {
        storedLabelNames = try storedLabelNames.naming(label, name)
        return storedLabelNames
    }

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

    func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        let items = try shown.map { shown in
            guard let item = storedMediaItems[shown.id] else { throw CatalogError.mediaItemNotFound(shown.id) }
            guard item.isStillInPlace(shown) else { throw CatalogError.mediaItemMoved(shown.id) }
            return item
        }
        let isReached: (MediaItem) -> Bool = { rating == .unrated || $0.canGetRating }
        let changed = items.filter { isReached($0) && $0.rating != rating }
        for item in changed {
            storedMediaItems[item.id] = item.withRating(rating)
            dueReads.give(item, rating: rating)
        }
        let photos = changed.map {
            RatingChange.Photo(
                itemID: $0.id, fileSize: $0.fileSize, modifiedAt: $0.modifiedAt, before: $0.rating, after: rating)
        }
        return (items.map { isReached($0) ? $0.withRating(rating) : $0 }, RatingChange(
            photos: photos, matchCount: matches.count, leftOutCount: items.count { !isReached($0) },
            otherCount: countOthers(photos)))
    }
}
