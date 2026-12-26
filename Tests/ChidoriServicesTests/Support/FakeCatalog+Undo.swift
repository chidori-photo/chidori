import ChidoriDomain
import ChidoriServices

extension FakeCatalog {
    func undo(_ change: AnnotationChange) throws -> UndoneChange {
        switch change {
        case .colorLabels(let change):
            let answer = UndoRule(items: itemsNow(change.photos), matches: matches).undo(change)
            for photo in answer.restored {
                storedMediaItems[photo.itemID] = storedMediaItems[photo.itemID]?.withColorLabel(photo.after)
            }
            return UndoneChange(
                change: .colorLabels(ColorLabelChange(photos: answer.restored, matchCount: matches.count)),
                leftOutCount: answer.leftOut.count)
        case .ratings(let change):
            let answer = UndoRule(items: itemsNow(change.photos), matches: matches).undo(change)
            for photo in answer.restored {
                storedMediaItems[photo.itemID] = storedMediaItems[photo.itemID]?.withRating(photo.after)
            }
            return UndoneChange(
                change: .ratings(RatingChange(
                    photos: answer.restored, matchCount: matches.count, otherCount: countOthers(answer.restored))),
                leftOutCount: answer.leftOut.count, leftOutOtherCount: answer.leftOutOtherCount)
        case .rename(let rename):
            guard let keyword = storedKeywords[rename.keywordID] else {
                return UndoneChange(change: .rename(KeywordRename(
                    keywordID: rename.keywordID, before: rename.before, after: rename.before)), leftOutCount: 0)
            }
            let isTaken: Bool
            do {
                _ = try renameKeyword(keyword.id, to: rename.before)
                isTaken = false
            } catch CatalogError.keywordNameTaken {
                isTaken = true
            }
            return UndoneChange(
                change: .rename(KeywordRename(
                    keywordID: keyword.id, before: keyword.name, after: isTaken ? keyword.name : rename.before)),
                leftOutCount: 0, takenName: isTaken ? rename.before : nil
            )
        case .keywords(let change):
            let back = try change.deletedKeywords.map { deleted in
                let parentID = deleted.parentID.flatMap { storedKeywords[$0]?.id }
                let name = try deleted.name.firstFree { keywordID(named: $0, inside: parentID) != nil }
                let keyword = Keyword(id: deleted.id, parentID: parentID, name: name)
                storedKeywords[keyword.id] = keyword
                return keyword
            }
            let answer = UndoRule(items: itemsNow(change.photos), matches: matches)
                .undo(change, existing: Set(storedKeywords.keys))
            let restored = try answer.restored.compactMap { photo -> KeywordChange.Photo? in
                guard let item = storedMediaItems[photo.itemID] else { return nil }
                var keywords = itemKeywords[item.id] ?? []
                let changed = photo.keywordIDs.filter { id in
                    change.kind == .added ? keywords.remove(id) != nil : keywords.insert(id).inserted
                }
                guard !changed.isEmpty else { return nil }
                try setKeywords(keywords, of: item)
                return .init(itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                             keywordIDs: changed)
            }
            var moves: [KeywordChange.Move] = []
            var notMoved: [KeywordName] = []
            for move in change.moves.reversed() {
                guard let keyword = storedKeywords[move.keywordID], keyword.parentID != move.before else { continue }
                let hasPlace = move.before.map { storedKeywords[$0] != nil } ?? true
                if hasPlace, self.move(keyword, into: move.before) == nil {
                    moves.append(.init(keywordID: keyword.id, before: keyword.parentID, after: move.before))
                } else {
                    notMoved.append(keyword.name)
                }
            }
            var deleted: [Keyword] = []
            for keyword in change.newKeywords.reversed()
            where !itemKeywords.values.contains(where: { $0.contains(keyword.id) })
                && !storedKeywords.values.contains(where: { $0.parentID == keyword.id }) {
                guard let now = storedKeywords.removeValue(forKey: keyword.id) else { continue }
                deleted.insert(now, at: 0)
            }
            return UndoneChange(
                change: .keywords(KeywordChange(
                    change.kind == .added ? .removed : .added, photos: restored,
                    newKeywords: back, deletedKeywords: deleted, moves: moves, matchCount: matches.count,
                    otherCount: countOthers(restored)
                )),
                leftOutCount: answer.leftOut.count,
                leftOutOtherCount: answer.leftOutOtherCount,
                newNames: zip(change.deletedKeywords, back).filter { $0.name != $1.name }.map {
                    KeywordRename(keywordID: $0.id, before: $0.name, after: $1.name)
                },
                notMoved: notMoved
            )
        }
    }

    /// How many of them can't get keywords or ratings.
    func countOthers(_ photos: [some ChangedPhoto]) -> Int {
        photos.count { storedMediaItems[$0.itemID]?.canGetKeywords == false }
    }

    private func itemsNow(_ photos: [some ChangedPhoto]) -> [Int64: UndoRule.Item] {
        photos.reduce(into: [:]) { items, photo in
            guard let item = storedMediaItems[photo.itemID] else { return }
            items[item.id] = UndoRule.Item(
                fileSize: item.fileSize, modifiedAt: item.modifiedAt, colorLabel: item.colorLabel,
                rating: item.rating,
                canGetKeywords: item.canGetKeywords)
        }
    }
}
