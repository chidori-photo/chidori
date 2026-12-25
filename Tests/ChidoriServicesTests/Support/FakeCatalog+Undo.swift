import ChidoriDomain
import ChidoriServices

extension FakeCatalog {
    func undo(_ change: AnnotationChange) throws -> UndoneChange {
        // Photos with something that a match brought.
        var foreign = 0
        switch change {
        case .colorLabels(let change):
            let photos = change.photos.filter { hasSameFile($0, change.madeAt) }
            let restored = photos.compactMap { photo -> ColorLabelChange.Photo? in
                guard let item = storedMediaItems[photo.itemID], item.colorLabel != photo.before else { return nil }
                guard item.colorLabel == photo.after,
                      !matches.broughtLabel(toItem: item.id, after: change.matchCount) else {
                    foreign += 1
                    return nil
                }
                storedMediaItems[item.id] = item.withColorLabel(photo.before)
                updateGiven(item.id, madeAt: change.madeAt) { given in
                    if change.isUndo, let label = photo.before { given.give(label, replacing: photo.after) }
                    if !change.isUndo, let label = photo.after { given.takeBack(label) }
                }
                return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt,
                             before: item.colorLabel, after: photo.before)
            }
            return UndoneChange(change: .colorLabels(ColorLabelChange(
                photos: restored, matchCount: matches.count, madeAt: change.madeAt, isUndo: !change.isUndo)),
                                leftOutCount: change.photos.count - photos.count + foreign)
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
            let photos = change.photos.filter { hasSameFile($0, change.madeAt) }
            var leftOutOthers = countOthers(change.photos) - countOthers(photos)
            let back = try change.deletedKeywords.map { deleted in
                let parentID = deleted.parentID.flatMap { storedKeywords[$0]?.id }
                let name = try deleted.name.firstFree { keywordID(named: $0, inside: parentID) != nil }
                let keyword = Keyword(id: deleted.id, parentID: parentID, name: name)
                storedKeywords[keyword.id] = keyword
                return keyword
            }
            let restored = try photos.compactMap { photo -> KeywordChange.Photo? in
                guard let item = storedMediaItems[photo.itemID] else { return nil }
                var keywords = itemKeywords[item.id] ?? []
                let own = photo.keywordIDs.filter { id in
                    change.kind == .removed ? storedKeywords[id] != nil
                        : !matches.broughtKeyword(id, toItem: item.id, after: change.matchCount)
                }
                if own.count < photo.keywordIDs.count {
                    foreign += 1
                    leftOutOthers += countOthers([photo])
                }
                let changed = own.filter { id in
                    change.kind == .added ? keywords.remove(id) != nil : keywords.insert(id).inserted
                }
                guard !changed.isEmpty else { return nil }
                try setKeywords(keywords, of: item)
                if (change.kind == .added) != change.isUndo {
                    updateGiven(item.id, madeAt: change.madeAt) { given in
                        if change.isUndo { given.give(keywordIDs: changed) } else { given.takeBack(keywordIDs: changed) }
                    }
                }
                return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt, keywordIDs: changed)
            }
            var moves: [KeywordChange.Move] = []
            var notMoved: [KeywordName] = []
            for move in change.moves.reversed() {
                guard let keyword = storedKeywords[move.keywordID], keyword.parentID != move.before else { continue }
                do {
                    guard move.before.map({ storedKeywords[$0] != nil }) ?? true else {
                        throw CatalogError.keywordNotFound(0)
                    }
                    try self.move(keyword, into: move.before)
                    moves.append(.init(keywordID: keyword.id, before: keyword.parentID, after: move.before))
                } catch {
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
                    madeAt: change.madeAt, isUndo: !change.isUndo,
                    otherCount: countOthers(restored)
                )),
                leftOutCount: change.photos.count - photos.count + foreign,
                leftOutOtherCount: leftOutOthers,
                newNames: zip(change.deletedKeywords, back).filter { $0.name != $1.name }.map {
                    KeywordRename(keywordID: $0.id, before: $0.name, after: $1.name)
                },
                notMoved: notMoved
            )
        }
    }

    /// How many of them can't get keywords.
    func countOthers(_ photos: [KeywordChange.Photo]) -> Int {
        photos.count { storedMediaItems[$0.itemID]?.canGetKeywords == false }
    }

    private func hasSameFile(_ photo: some ChangedPhoto, _ madeAt: Int) -> Bool {
        storedMediaItems[photo.itemID].map {
            photo.hasSameFile(size: $0.fileSize, modifiedAt: $0.modifiedAt)
                && !matches.wasForOtherPhoto(photo.itemID, madeAt: madeAt)
        } ?? false
    }
}
