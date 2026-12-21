import Foundation
import ChidoriDomain
import ChidoriServices

/// Lazy loading of media item models for visible IDs in the current folder
/// snapshot. The snapshot is complete, while `folderContents.items` grows by
/// canonical-order pages as cells request missing IDs.
extension AppModel {
    /// Replaces the displayed folder contents and invalidates pending page loads.
    func setFolderContents(_ contents: FolderContents?) {
        itemLoadGeneration += 1
        pendingItemLoads.removeAll()
        folderContents = contents
    }

    /// Requests item metadata for snapshot IDs that are not yet loaded.
    func loadItemsIfNeeded(ids: [Int64]) {
        guard let environment,
              let contents = folderContents,
              !contents.snapshot.isEmpty else {
            return
        }
        let loadedIDs = Set(contents.items.map(\.id))
        var missing: [Int64] = []
        var seen = Set<Int64>()
        for id in ids where id > 0 {
            if !loadedIDs.contains(id),
               !pendingItemLoads.contains(id),
               seen.insert(id).inserted {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else {
            return
        }
        let folderID = contents.folder.id
        let generation = itemLoadGeneration
        let requestIDs = missing
        pendingItemLoads.formUnion(requestIDs)
        let service = environment.getMediaItems
        Task { @MainActor [weak self] in
            let fetched: [MediaItem]
            do {
                fetched = try await Task.detached(priority: .userInitiated) {
                    try service.execute(ids: requestIDs)
                }.value
            } catch {
                guard let self else { return }
                for id in requestIDs {
                    self.pendingItemLoads.remove(id)
                }
                return
            }
            guard let self else { return }
            for id in requestIDs {
                self.pendingItemLoads.remove(id)
            }
            guard generation == self.itemLoadGeneration,
                  let current = self.folderContents,
                  current.folder.id == folderID else {
                return
            }
            let requested = Set(requestIDs)
            var byID = Dictionary(uniqueKeysWithValues: current.items.map { ($0.id, $0) })
            var changed = false
            for item in fetched where requested.contains(item.id)
                && item.folderID == folderID
                && byID[item.id] == nil {
                byID[item.id] = item
                changed = true
            }
            guard changed else { return }
            let merged = byID.values.sorted {
                if $0.path.canonicalKey != $1.path.canonicalKey {
                    return $0.path.canonicalKey < $1.path.canonicalKey
                }
                return $0.id < $1.id
            }
            self.folderContents = FolderContents(
                folder: current.folder,
                snapshot: current.snapshot,
                items: merged
            )
        }
    }
}
