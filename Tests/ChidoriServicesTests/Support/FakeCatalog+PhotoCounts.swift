import ChidoriDomain
import ChidoriServices

extension FakeCatalog: PhotoCountCatalog {
    func photoCounts() async throws -> [PhotoCount] {
        storedFolders.values.sorted { $0.id < $1.id }.map { folder in
            PhotoCount(
                folderID: folder.id, parentID: folder.parentID, indexState: folder.indexState,
                itemCount: storedMediaItems.values.count {
                    $0.folderID == folder.id && !$0.isMissing && $0.kind != .unsupported
                }
            )
        }
    }

    func photoCountsOfKeywords() async throws -> [Int64: Int] {
        var count = KeywordPhotoCount(keywords: storedKeywords.values.map { ($0.id, $0.parentID) })
        for item in storedMediaItems.values where !item.isMissing && item.kind != .unsupported {
            count.addItem(with: Array(itemKeywords[item.id] ?? []))
        }
        return count.totals
    }

    func photoCount(inSmartCollection id: Int64) async throws -> CollectionPhotoCount {
        let items = try items(inSmartCollection: id)
        let uses = CollectionUses(storedSmartCollections.mapValues(\.rules.usedCollectionIDs))
        let rules = storedSmartCollections.filter { uses.needed(for: id).contains($0.key) }.mapValues(\.rules)
        let named = rules.values.flatMap(\.targets).compactMap { target -> Int64? in
            if case .keyword(let id) = target { id } else { nil }
        }
        let keywordIDs = storedKeywords.keys.filter { keyword in
            named.contains { isInside(keyword, $0) { storedKeywords[$0]?.parentID } }
        }
        return CollectionPhotoCount(
            photoCount: try await photoCount(ofItems: items.map(\.id)),
            basis: CollectionCountBasis(rules: rules, keywordIDs: Set(keywordIDs)))
    }

    func photoCount(ofItems itemIDs: [Int64]) async throws -> Int {
        itemIDs.count { id in
            storedMediaItems[id].map { !$0.isMissing && $0.kind != .unsupported } ?? true
        }
    }
}
