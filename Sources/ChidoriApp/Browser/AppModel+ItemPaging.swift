import Foundation
import ChidoriDomain
import ChidoriServices

/// Paged loading of media item models for visible IDs in the current folder
/// snapshot. The snapshot is complete, while `folderContents.items` grows by
/// canonical-order pages as cells request missing IDs.
extension AppModel {
    /// Replaces the displayed folder contents, invalidating pending page loads
    /// and advancing the snapshot revision so grid selection can re-resolve.
    func setFolderContents(_ contents: FolderContents?) {
        itemLoadGeneration += 1
        pendingItemLoads.removeAll()
        queuedItemLoadIDs.removeAll()
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        let previousFolderID = folderContents?.folder.id
        folderContents = contents
        folderSnapshotRevision += 1
        guard let contents else {
            itemPositionCache = nil
            unavailableItemIDs.removeAll()
            return
        }
        updateItemPositionCache(for: contents.snapshot)
        if previousFolderID != contents.folder.id {
            unavailableItemIDs.removeAll()
        } else {
            let presentIDs = Set(contents.items.map(\.id))
            unavailableItemIDs.subtract(presentIDs)
        }
    }

    /// Merges a newly loaded page with lazily loaded items when the selected
    /// folder is still indexing, so live polls do not drop pages or selection.
    func preservingLoadedPages(in loaded: FolderContents) -> FolderContents {
        guard let previous = folderContents,
              previous.folder.id == loaded.folder.id,
              previous.folder.indexState == .indexing
                  || loaded.folder.indexState == .indexing else {
            return loaded
        }
        var byID = Dictionary(uniqueKeysWithValues: loaded.items.map { ($0.id, $0) })
        for item in previous.items where byID[item.id] == nil {
            byID[item.id] = item
        }
        let positions = itemPositions(for: loaded.snapshot)
        return FolderContents(
            folder: loaded.folder,
            snapshot: loaded.snapshot,
            items: Self.sortedMediaItems(Array(byID.values), positions: positions)
        )
    }

    /// Requests item metadata for snapshot IDs that are not yet loaded.
    /// Calls made close together are coalesced into one catalog lookup.
    func loadItemsIfNeeded(ids: [Int64]) {
        guard let contents = folderContents, !contents.snapshot.isEmpty else {
            return
        }
        let loadedIDs = Set(contents.items.map(\.id))
        for id in ids where id > 0 {
            if loadedIDs.contains(id)
                || pendingItemLoads.contains(id)
                || unavailableItemIDs.contains(id)
                || queuedItemLoadIDs.contains(id) {
                continue
            }
            queuedItemLoadIDs.insert(id)
        }
        guard !queuedItemLoadIDs.isEmpty, itemLoadFlushTask == nil else {
            return
        }
        itemLoadFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(10))
            guard let self else { return }
            self.itemLoadFlushTask = nil
            self.flushQueuedItemLoads()
        }
    }

    private func flushQueuedItemLoads() {
        guard let environment, let contents = folderContents else {
            queuedItemLoadIDs.removeAll()
            return
        }
        let requestedIDs = Array(queuedItemLoadIDs)
        queuedItemLoadIDs.removeAll()
        let loadedIDs = Set(contents.items.map(\.id))
        let missing = requestedIDs.filter {
            !loadedIDs.contains($0)
                && !pendingItemLoads.contains($0)
                && !unavailableItemIDs.contains($0)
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
                guard let self, generation == self.itemLoadGeneration else {
                    return
                }
                self.pendingItemLoads.subtract(requestIDs)
                self.unavailableItemIDs.formUnion(requestIDs)
                return
            }
            guard let self, generation == self.itemLoadGeneration else {
                return
            }
            self.pendingItemLoads.subtract(requestIDs)
            guard let current = self.folderContents,
                  current.folder.id == folderID else {
                return
            }
            let requested = Set(requestIDs)
            let validFetched = fetched.filter {
                requested.contains($0.id)
                    && $0.folderID == folderID
                    && $0.path.isDirectChild(of: current.folder.path)
            }
            let foundIDs = Set(validFetched.map(\.id))
            self.unavailableItemIDs.subtract(foundIDs)
            self.unavailableItemIDs.formUnion(requestIDs.filter { !foundIDs.contains($0) })
            var byID = Dictionary(
                uniqueKeysWithValues: current.items.map { ($0.id, $0) }
            )
            var changed = false
            for item in validFetched where byID[item.id] == nil {
                byID[item.id] = item
                changed = true
            }
            guard changed else { return }
            let positions = self.itemPositionCache?.positions
                ?? Self.makePositionMap(current.snapshot)
            self.folderContents = FolderContents(
                folder: current.folder,
                snapshot: current.snapshot,
                items: Self.sortedMediaItems(Array(byID.values), positions: positions)
            )
        }
    }

    /// Caches the ID-to-position map for one immutable snapshot so lazy page
    /// loads never rebuild it over the whole folder.
    private func updateItemPositionCache(for snapshot: MediaIDSnapshot) {
        if let cache = itemPositionCache, cache.snapshot == snapshot {
            return
        }
        itemPositionCache = (snapshot, Self.makePositionMap(snapshot))
    }

    private func itemPositions(for snapshot: MediaIDSnapshot) -> [Int64: Int] {
        if let cache = itemPositionCache, cache.snapshot == snapshot {
            return cache.positions
        }
        updateItemPositionCache(for: snapshot)
        return itemPositionCache?.positions ?? [:]
    }

    private static func makePositionMap(_ snapshot: MediaIDSnapshot) -> [Int64: Int] {
        Dictionary(
            uniqueKeysWithValues: snapshot.itemIDs.enumerated().map { ($1, $0) }
        )
    }

    /// Orders loaded item models by their position in the immutable snapshot,
    /// so the current sort order holds even while pages load or indexing
    /// refreshes the snapshot.
    private static func sortedMediaItems(
        _ items: [MediaItem],
        positions: [Int64: Int]
    ) -> [MediaItem] {
        items.sorted { lhs, rhs in
            let left = positions[lhs.id] ?? Int.max
            let right = positions[rhs.id] ?? Int.max
            if left != right {
                return left < right
            }
            return lhs.id < rhs.id
        }
    }
}
