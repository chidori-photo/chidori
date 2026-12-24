import ChidoriDomain
import ChidoriServices

extension FakeCatalog: KeywordCatalog {
    func keywordTree() throws -> KeywordTree {
        try KeywordTree(Array(storedKeywords.values))
    }

    func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> [Int64: Int] {
        itemIDs.reduce(into: [:]) { counts, id in
            for keywordID in itemKeywords[id] ?? [] { counts[keywordID, default: 0] += 1 }
        }
    }

    func addKeywords(_ choices: [KeywordChoice], to shown: [MediaItem]) throws -> KeywordChange {
        guard !choices.isEmpty, !shown.isEmpty else { return KeywordChange(.added) }
        var known = storedKeywords
        var nextID = nextKeywordID
        var new: [Keyword] = []
        var chosen: [Int64] = []
        for choice in choices {
            var id: Int64?
            switch choice {
            case .existing(let existing):
                guard known[existing] != nil else { throw CatalogError.keywordNotFound(existing) }
                id = existing
            case .new(let path, let parentID):
                if let parentID, known[parentID] == nil { throw CatalogError.keywordNotFound(parentID) }
                id = parentID
                for name in path.names {
                    let same = known.values.first {
                        $0.parentID == id && $0.name.canonicalText == name.canonicalText
                    }
                    if let same {
                        id = same.id
                    } else {
                        let keyword = Keyword(id: nextID, parentID: id, name: name)
                        nextID += 1
                        known[keyword.id] = keyword
                        new.append(keyword)
                        id = keyword.id
                    }
                }
            }
            if let id, !chosen.contains(id) { chosen.append(id) }
        }
        try requireInPlace(shown)
        storedKeywords = known
        let photos = try change(shown) { has in chosen.filter { has.insert($0).inserted } }
        nextKeywordID = nextID
        return KeywordChange(.added, photos: photos, newKeywords: new, matchCount: matches.count)
    }

    func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        guard !shown.isEmpty else { return KeywordChange(.removed) }
        try requireInPlace(shown)
        guard storedKeywords[keywordID] != nil else { throw CatalogError.keywordNotFound(keywordID) }
        let photos = try change(shown) { has in has.remove(keywordID).map { [$0] } ?? [] }
        return KeywordChange(.removed, photos: photos, matchCount: matches.count)
    }

    func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        let ids = Set(try branch(keywordID).map(\.id))
        return KeywordDeletionSize(
            keywordCount: ids.count, photoCount: itemKeywords.values.count { !$0.isDisjoint(with: ids) })
    }

    func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename {
        guard let keyword = storedKeywords[keywordID] else { throw CatalogError.keywordNotFound(keywordID) }
        if let other = self.keywordID(named: name, inside: keyword.parentID), other != keywordID {
            throw CatalogError.keywordNameTaken(by: other)
        }
        storedKeywords[keywordID] = Keyword(id: keywordID, parentID: keyword.parentID, name: name)
        return KeywordRename(keywordID: keywordID, before: keyword.name, after: name)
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
