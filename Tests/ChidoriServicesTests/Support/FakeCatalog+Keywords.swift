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
        let photos = try change(shown) { has in chosen.filter { has.insert($0).inserted } }
        storedKeywords = known
        nextKeywordID = nextID
        return KeywordChange(.added, photos: photos, newKeywords: new, matchCount: matches.count)
    }

    func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        guard !shown.isEmpty else { return KeywordChange(.removed) }
        let photos = try change(shown) { has in has.remove(keywordID).map { [$0] } ?? [] }
        guard storedKeywords[keywordID] != nil else { throw CatalogError.keywordNotFound(keywordID) }
        return KeywordChange(.removed, photos: photos, matchCount: matches.count)
    }

    /// Changes the keywords of all items or none. `body` returns those that changed.
    private func change(
        _ shown: [MediaItem], _ body: (inout Set<Int64>) -> [Int64]
    ) throws -> [KeywordChange.Photo] {
        for shown in shown {
            guard let item = storedMediaItems[shown.id] else { throw CatalogError.mediaItemNotFound(shown.id) }
            guard item.isStillInPlace(shown) else { throw CatalogError.mediaItemMoved(shown.id) }
        }
        return try shown.compactMap { shown in
            guard let item = storedMediaItems[shown.id] else { return nil }
            var keywords = itemKeywords[shown.id] ?? []
            let changed = body(&keywords)
            guard !changed.isEmpty else { return nil }
            itemKeywords[shown.id] = keywords.isEmpty ? nil : keywords
            storedMediaItems[shown.id] = try item.copy(path: item.path, hasKeywords: !keywords.isEmpty)
            return .init(itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt, keywordIDs: changed)
        }
    }
}
