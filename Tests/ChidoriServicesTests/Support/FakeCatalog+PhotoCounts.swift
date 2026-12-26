import ChidoriDomain
import ChidoriServices

extension FakeCatalog: PhotoCountCatalog {
    func photoCounts() async throws -> [PhotoCount] {
        storedFolders.values.sorted { $0.id < $1.id }.map { folder in
            PhotoCount(
                folderID: folder.id, parentID: folder.parentID, indexState: folder.indexState,
                wasChecked: folder.lastCheckedAt != nil, isMissing: folder.isMissing,
                itemCount: storedMediaItems.values.count {
                    $0.folderID == folder.id && !$0.isMissing && $0.kind != .unsupported
                }
            )
        }
    }
}
