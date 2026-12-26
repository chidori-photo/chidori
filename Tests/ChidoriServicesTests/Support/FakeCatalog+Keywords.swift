import ChidoriDomain
import ChidoriServices

extension FakeCatalog: KeywordCatalog {
    func keywordTree() throws -> KeywordTree {
        try KeywordTree(Array(storedKeywords.values))
    }

    func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> KeywordCounts {
        let items = itemIDs.compactMap { storedMediaItems[$0] }
        func counts(_ items: [MediaItem]) -> [Int64: Int] {
            items.reduce(into: [:]) { counts, item in
                for keywordID in itemKeywords[item.id] ?? [] { counts[keywordID, default: 0] += 1 }
            }
        }
        let photos = items.filter(\.canGetKeywords)
        let others = items.filter { !$0.canGetKeywords }
        return KeywordCounts(
            photoCount: photos.count, otherCount: others.count, onPhotos: counts(photos), onOthers: counts(others))
    }

    func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove], to shown: [MediaItem]
    ) throws -> KeywordChange {
        guard !choices.isEmpty, !shown.isEmpty else {
            guard moves.isEmpty else { throw CatalogError.invalidKeywordMoves }
            return KeywordChange(.added)
        }
        guard Set(moves.map(\.keywordID)).count == moves.count else { throw CatalogError.invalidKeywordMoves }
        try requireInPlace(shown)
        let photosShown = shown.filter { storedMediaItems[$0.id]?.canGetKeywords == true }
        guard !photosShown.isEmpty else { throw CatalogError.noItemCanGetKeywords }
        let (before, nextID) = (storedKeywords, nextKeywordID)
        do {
            var new: [Keyword] = []
            var moved: [KeywordChange.Move] = []
            var leftPlaces: [Keyword] = []
            for move in moves {
                let parentID = try findOrCreate(move.target, &new)
                guard let keyword = storedKeywords[move.keywordID] else {
                    throw CatalogError.keywordNotFound(move.keywordID)
                }
                guard keyword.parentID != parentID else { continue }
                if let refusal = self.move(keyword, into: parentID) { throw refusal }
                moved.append(.init(keywordID: keyword.id, before: keyword.parentID, after: parentID))
                leftPlaces.append(keyword)
            }
            var chosen: [Int64] = []
            for choice in choices {
                let id = try findOrCreate(choice, &new)
                if !chosen.contains(id) { chosen.append(id) }
            }
            guard !leftPlaces.contains(where: { left in new.contains { $0.hasSamePlace(as: left) } }) else {
                throw CatalogError.invalidKeywordTree
            }
            let before = storedMediaItems
            let photos = try change(photosShown) { has in chosen.filter { has.insert($0).inserted } }
            for photo in photos { before[photo.itemID].map { dueReads.give($0, keywordIDs: photo.keywordIDs) } }
            return KeywordChange(
                .added, photos: photos, newKeywords: new, moves: moved, matchCount: matches.count,
                leftOutCount: shown.count - photosShown.count)
        } catch {
            (storedKeywords, nextKeywordID) = (before, nextID)
            throw error
        }
    }

    private func findOrCreate(_ choice: KeywordChoice, _ new: inout [Keyword]) throws -> Int64 {
        switch choice {
        case .existing(let id):
            guard storedKeywords[id] != nil else { throw CatalogError.keywordNotFound(id) }
            return id
        case .new(let path, let parentID):
            if let parentID, storedKeywords[parentID] == nil { throw CatalogError.keywordNotFound(parentID) }
            func inside(_ parentID: Int64?, _ name: KeywordName) -> Int64 {
                if let known = keywordID(named: name, inside: parentID) { return known }
                let keyword = Keyword(id: nextKeywordID, parentID: parentID, name: name)
                nextKeywordID += 1
                storedKeywords[keyword.id] = keyword
                new.append(keyword)
                return keyword.id
            }
            return path.rest.reduce(inside(parentID, path.first), inside)
        }
    }

    private var keywordPlaces: [KeywordTree.Place] { storedKeywords.values.map(KeywordTree.Place.init) }

    /// Puts a keyword into another one, or at the top. Returns why it can't be there, as the
    /// catalog does.
    func move(_ keyword: Keyword, into parentID: Int64?) -> CatalogError? {
        do throws(CatalogError) {
            try KeywordTree.checkMove(of: keyword, into: parentID, among: keywordPlaces)
        } catch {
            return error
        }
        storedKeywords[keyword.id] = Keyword(id: keyword.id, parentID: parentID, name: keyword.name)
        return nil
    }

    func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        guard !shown.isEmpty else { return KeywordChange(.removed) }
        try requireInPlace(shown)
        guard storedKeywords[keywordID] != nil else { throw CatalogError.keywordNotFound(keywordID) }
        let photos = try change(shown) { has in has.remove(keywordID).map { [$0] } ?? [] }
        return KeywordChange(
            .removed, photos: photos, matchCount: matches.count, otherCount: countOthers(photos))
    }

    func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        let ids = Set(try branch(keywordID).map(\.id))
        return KeywordDeletionSize(
            keywordCount: ids.count, photoCount: itemKeywords.values.count { !$0.isDisjoint(with: ids) })
    }

    func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename {
        guard let keyword = storedKeywords[keywordID] else { throw CatalogError.keywordNotFound(keywordID) }
        try KeywordTree.checkRename(of: keyword, to: name, among: keywordPlaces)
        storedKeywords[keywordID] = Keyword(id: keywordID, parentID: keyword.parentID, name: name)
        return KeywordRename(keywordID: keywordID, before: keyword.name, after: name)
    }

    func moveKeyword(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange {
        guard let keyword = storedKeywords[keywordID] else { throw CatalogError.keywordNotFound(keywordID) }
        if let parentID, storedKeywords[parentID] == nil { throw CatalogError.keywordNotFound(parentID) }
        guard keyword.parentID != parentID else { return KeywordChange(.added) }
        if let refusal = move(keyword, into: parentID) { throw refusal }
        return KeywordChange(
            .added, moves: [.init(keywordID: keywordID, before: keyword.parentID, after: parentID)],
            matchCount: matches.count)
    }

    func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        let deleted = try branch(keywordID)
        let ids = Set(deleted.map(\.id))
        var photos: [KeywordChange.Photo] = []
        for (itemID, keywords) in itemKeywords.sorted(by: { $0.key < $1.key }) {
            guard let item = storedMediaItems[itemID], !keywords.isDisjoint(with: ids) else { continue }
            let left = keywords.subtracting(ids)
            try setKeywords(left, of: item)
            photos.append(.init(itemID: itemID, fileSize: item.fileSize, modifiedAt: item.modifiedAt,
                                keywordIDs: keywords.intersection(ids).sorted()))
        }
        for id in ids { storedKeywords[id] = nil }
        return KeywordChange(.removed, photos: photos, deletedKeywords: deleted, matchCount: matches.count)
    }

    func keywordID(named name: KeywordName, inside parentID: Int64?) -> Int64? {
        storedKeywords.values.first {
            $0.parentID == parentID && $0.name.canonicalText == name.canonicalText
        }?.id
    }

    /// A keyword and those nested in it, level by level.
    private func branch(_ keywordID: Int64) throws -> [Keyword] {
        guard let keyword = storedKeywords[keywordID] else { throw CatalogError.keywordNotFound(keywordID) }
        var found = [keyword]
        var level = [keyword]
        while !level.isEmpty {
            level = level
                .flatMap { parent in storedKeywords.values.filter { $0.parentID == parent.id } }
                .sorted { $0.id < $1.id }
            found += level
        }
        return found
    }

    /// Changes the keywords of items that are in place. `body` returns those that changed.
    private func change(
        _ shown: [MediaItem], _ body: (inout Set<Int64>) -> [Int64]
    ) throws -> [KeywordChange.Photo] {
        try shown.compactMap { shown in
            guard let item = storedMediaItems[shown.id] else { return nil }
            var keywords = itemKeywords[shown.id] ?? []
            let changed = body(&keywords)
            guard !changed.isEmpty else { return nil }
            try setKeywords(keywords, of: item)
            return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt, keywordIDs: changed)
        }
    }

    private func requireInPlace(_ shown: [MediaItem]) throws {
        for shown in shown {
            guard let item = storedMediaItems[shown.id] else { throw CatalogError.mediaItemNotFound(shown.id) }
            guard item.isStillInPlace(shown) else { throw CatalogError.mediaItemMoved(shown.id) }
        }
    }

    /// Like SQLite, it refuses links to keywords that don't exist.
    func setKeywords(_ keywords: Set<Int64>, of item: MediaItem) throws {
        guard keywords.allSatisfy({ storedKeywords[$0] != nil }) else { throw CatalogError.storageFailure }
        itemKeywords[item.id] = keywords.isEmpty ? nil : keywords
        storedMediaItems[item.id] = try item.copy(path: item.path, hasKeywords: !keywords.isEmpty)
    }
}
