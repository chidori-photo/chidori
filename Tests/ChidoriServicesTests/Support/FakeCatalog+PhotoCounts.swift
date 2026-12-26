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
}
