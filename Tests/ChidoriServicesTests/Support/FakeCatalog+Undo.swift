import ChidoriDomain
import ChidoriServices

extension FakeCatalog {
    func undo(_ change: AnnotationChange) throws -> UndoneChange {
        switch change {
        case .colorLabels(let change):
            let photos = change.photos.filter(hasSameFile)
            let restored = photos.compactMap { photo -> ColorLabelChange.Photo? in
                guard let item = storedMediaItems[photo.itemID], item.colorLabel != photo.before else { return nil }
                storedMediaItems[item.id] = item.withColorLabel(photo.before)
                return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt,
                             before: item.colorLabel, after: photo.before)
            }
            return UndoneChange(change: .colorLabels(ColorLabelChange(photos: restored)),
                                leftOutCount: change.photos.count - photos.count)
        case .keywords(let change):
            let photos = change.photos.filter(hasSameFile)
            for keyword in change.deletedKeywords { storedKeywords[keyword.id] = keyword }
            let restored = try photos.compactMap { photo -> KeywordChange.Photo? in
                guard let item = storedMediaItems[photo.itemID] else { return nil }
                var keywords = itemKeywords[item.id] ?? []
                let changed = photo.keywordIDs.filter { id in
                    change.kind == .added ? keywords.remove(id) != nil : keywords.insert(id).inserted
                }
                guard !changed.isEmpty else { return nil }
                itemKeywords[item.id] = keywords.isEmpty ? nil : keywords
                storedMediaItems[item.id] = try item.copy(path: item.path, hasKeywords: !keywords.isEmpty)
                return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt, keywordIDs: changed)
            }
            var deleted: [Keyword] = []
            for keyword in change.newKeywords.reversed()
            where !itemKeywords.values.contains(where: { $0.contains(keyword.id) })
                && !storedKeywords.values.contains(where: { $0.parentID == keyword.id }) {
                storedKeywords[keyword.id] = nil
                deleted.insert(keyword, at: 0)
            }
            return UndoneChange(
                change: .keywords(KeywordChange(
                    change.kind == .added ? .removed : .added, photos: restored,
                    newKeywords: change.deletedKeywords, deletedKeywords: deleted
                )),
                leftOutCount: change.photos.count - photos.count
            )
        }
    }

    private func hasSameFile(_ photo: some ChangedPhoto) -> Bool {
        storedMediaItems[photo.itemID].map {
            photo.hasSameFile(size: $0.fileSize, modifiedAt: $0.modifiedAt)
        } ?? false
    }
}
