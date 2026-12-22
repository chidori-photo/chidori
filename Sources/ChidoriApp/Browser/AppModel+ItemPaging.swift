import Foundation
import ChidoriDomain
import ChidoriServices

/// Paged loading of media item models for visible IDs in the current folder
/// snapshot. The snapshot is complete, while `folderContents.items` grows by
/// canonical-order pages as cells request missing IDs.
extension AppModel {
    /// Replaces the displayed folder contents, invalidating pending page loads
    /// and advancing the snapshot revision so grid selection can re-resolve.
    /// `outdatedItemIDs` names the items that must be read again when shown.
    func setFolderContents(
        _ contents: FolderContents?,
        outdatedItemIDs: Set<Int64> = []
    ) {
        itemLoadGeneration += 1
        pendingItemLoads.removeAll()
        queuedItemLoadIDs.removeAll()
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        let previousFolderID = folderContents?.folder.id
        folderContents = contents
        self.outdatedItemIDs = outdatedItemIDs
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

    /// Shows contents just read from the catalog.
    ///
    /// When the folder was already open, everything the user has loaded stays:
    /// items beyond the page that was read, thumbnails of unchanged files and
    /// the selection. Only what left the folder goes away. The kept items may
    /// have changed too, but reading all of them again would be slow after a
    /// long scroll. They are marked in `outdatedItemIDs` instead, and each is
    /// read again when a cell shows or prefetches it. The selected item is read
    /// right away, because its details are shown even while it is out of view.
    func showFolderContents(_ loaded: FolderContents) {
        guard let previous = folderContents,
              previous.folder.id == loaded.folder.id else {
            clearThumbnailState()
            setFolderContents(loaded)
            return
        }
        let positions = itemPositions(for: loaded.snapshot)
        let readIDs = Set(loaded.items.map(\.id))
        let kept = previous.items.filter {
            !readIDs.contains($0.id) && positions[$0.id] != nil
        }
        let items = kept.isEmpty
            ? loaded.items
            : Self.sortedMediaItems(loaded.items + kept, positions: positions)
        invalidateChangedThumbnails(previousItems: previous.items, newItems: items)
        setFolderContents(
            FolderContents(folder: loaded.folder, snapshot: loaded.snapshot, items: items),
            outdatedItemIDs: Set(kept.map(\.id))
        )
        guard let selectedItemID else {
            return
        }
        if positions[selectedItemID] == nil {
            selectItem(nil)
        } else if outdatedItemIDs.contains(selectedItemID) {
            loadItemsIfNeeded(ids: [selectedItemID])
        }
    }

    /// Merges items just read from the catalog into the loaded ones, and drops
    /// `goneIDs`, which the catalog no longer has in this folder. A changed file
    /// also loses its thumbnail, so its cell requests a new one.
    func showReadItems(_ read: [MediaItem], removing goneIDs: Set<Int64> = []) {
        guard let current = folderContents else {
            return
        }
        outdatedItemIDs.subtract(read.map(\.id))
        outdatedItemIDs.subtract(goneIDs)
        var byID = Dictionary(uniqueKeysWithValues: current.items.map { ($0.id, $0) })
        var replaced: [MediaItem] = []
        var changed = false
        for item in read where byID[item.id] != item {
            // `updateValue` returns the value it replaced, or nil for a new key.
            if let old = byID.updateValue(item, forKey: item.id) {
                replaced.append(old)
            }
            changed = true
        }
        for id in goneIDs {
            if let old = byID.removeValue(forKey: id) {
                replaced.append(old)
                changed = true
            }
        }
        // Unchanged items don't need another view update.
        guard changed else {
            return
        }
        invalidateChangedThumbnails(previousItems: replaced, newItems: read)
        folderContents = FolderContents(
            folder: current.folder,
            snapshot: current.snapshot,
            items: Self.sortedMediaItems(
                Array(byID.values),
                positions: itemPositions(for: current.snapshot)
            )
        )
    }

    /// The items whose cells the grid and the filmstrip show now.
    var visibleItemIDs: Set<Int64> {
        var ids: Set<Int64> = []
        for visibleIDs in visibleItemIDsByView.values {
            ids.formUnion(visibleIDs())
        }
        return ids
    }

    /// Notes that a cell shows this item, so its thumbnail is released later
    /// than others.
    func noteItemShown(_ id: Int64) {
        if case .loaded = thumbnailStates[id] {
            thumbnailRecency.use(id)
        }
    }

    /// Requests item metadata for snapshot IDs that are not yet loaded, or
    /// that were loaded before the last refresh and may be out of date.
    /// Calls made close together are coalesced into one catalog lookup.
    func loadItemsIfNeeded(ids: [Int64]) {
        guard let contents = folderContents, !contents.snapshot.isEmpty else {
            return
        }
        // `lazy` builds the set on first use, which outdated items never need.
        lazy var loadedIDs = Set(contents.items.map(\.id))
        for id in ids where id > 0 {
            if (!outdatedItemIDs.contains(id) && loadedIDs.contains(id))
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
        lazy var loadedIDs = Set(contents.items.map(\.id))
        let missing = requestedIDs.filter {
            (outdatedItemIDs.contains($0) || !loadedIDs.contains($0))
                && !pendingItemLoads.contains($0)
                && !unavailableItemIDs.contains($0)
        }
        guard !missing.isEmpty else {
            return
        }
        let folderID = contents.folder.id
        let generation = itemLoadGeneration
        let requestIDs = missing
        let outdatedRequestIDs = outdatedItemIDs.intersection(requestIDs)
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
                // Old details are better than none: outdated items stay as they
                // are, and are read again the next time they are shown.
                self.unavailableItemIDs.formUnion(
                    requestIDs.filter { !outdatedRequestIDs.contains($0) }
                )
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
            // An item that is no longer outdated got newer details while this
            // read was running, for example a color label. Keep those.
            let requested = Set(requestIDs.filter {
                !outdatedRequestIDs.contains($0) || self.outdatedItemIDs.contains($0)
            })
            let validFetched = fetched.filter {
                requested.contains($0.id)
                    && $0.folderID == folderID
                    // The folder's name may have a new spelling since it was
                    // opened. Its items still belong to it.
                    && $0.path.isInside(current.folder.path)
            }
            let foundIDs = Set(validFetched.map(\.id))
            self.unavailableItemIDs.subtract(foundIDs)
            let goneIDs = requested.subtracting(foundIDs)
            self.unavailableItemIDs.formUnion(goneIDs)
            self.showReadItems(validFetched, removing: goneIDs)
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
