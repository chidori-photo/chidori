import Foundation
import ChidoriDomain
import ChidoriServices

/// Loading and releasing the details of photos and videos in the open folder.
///
/// The folder's order is complete from the start. The details are read as cells
/// ask for them, and those not used for longest are released again, so a long
/// scroll doesn't fill the memory.
extension AppModel {
    /// Replaces the open folder or its order. Reads that are still running are
    /// for the earlier one, so their results are dropped. The new revision makes
    /// the grid show the order and find the selection again.
    func setFolderContents(_ contents: OpenFolderContents?) {
        itemLoadGeneration += 1
        pendingItemLoads.removeAll()
        queuedItemLoadIDs.removeAll()
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        folderContents = contents
        folderSnapshotRevision += 1
    }

    /// Shows contents just read from the catalog.
    ///
    /// When the folder was already open, everything the user has loaded stays:
    /// items beyond the page that was read, thumbnails of unchanged files and
    /// the selection. The kept items may have changed too, but reading all of
    /// them again would be slow after a long scroll. They are marked as outdated
    /// instead, and each is read again when a cell shows or prefetches it. The
    /// active item is read right away.
    ///
    /// Items that left the folder aren't looked for, which would take long in a
    /// folder of millions. Nothing shows them anymore, so they are soon released.
    func showFolderContents(_ loaded: FolderContents) {
        // Used once: later, the same item can stand for another photo.
        defer { selectionReplacements.removeAll() }
        let loadedItems: LoadedMediaItems
        let previousOrder = folderContents?.snapshot.itemIDs ?? []
        if let previous = folderContents, previous.folder.id == loaded.folder.id {
            loadedItems = previous.loadedItems
            loadedItems.markAllOutdated()
        } else {
            clearThumbnailState()
            loadedItems = LoadedMediaItems()
        }
        setFolderContents(OpenFolderContents(
            folder: loaded.folder,
            snapshot: loaded.snapshot,
            loadedItems: loadedItems
        ))
        showReadItems(loaded.items)
        updateSelection(from: previousOrder)
        shownSwapNumber = loaded.swapNumber
    }

    /// The items that were swapped since the open view was read, each with the one
    /// that has its photo now.
    var swapsSinceShown: [Int64: Int64] {
        environment?.catalogStore.mediaItemSwaps().partners(after: shownSwapNumber) ?? [:]
    }

    /// Adds items just read from the catalog to the loaded ones, and drops
    /// `goneIDs`, which the catalog no longer has in this folder. A changed file
    /// also loses its thumbnail, so its cell requests a new one.
    func showReadItems(_ read: [MediaItem], removing goneIDs: Set<Int64> = []) {
        guard let loadedItems = folderContents?.loadedItems else {
            return
        }
        let changesBefore = loadedItems.changeCount
        let swapped = selection.isEmpty ? [:] : swapsSinceShown
        for item in read {
            if let old = loadedItems.insert(item) {
                if !item.isSameFile(as: old) {
                    invalidateThumbnail(for: item.id)
                    deselect(item, ifItIsAnotherPhotoThan: old)
                }
            } else if let other = swapped[item.id], selection.contains(item.id), !selection.contains(other) {
                // Nobody saw its details before, but it was selected as another photo.
                deselectItem(item.id)
            }
        }
        if !unavailableItemIDs.isEmpty {
            unavailableItemIDs.subtract(read.map(\.id))
        }
        for id in goneIDs {
            loadedItems.remove(id)
            invalidateThumbnail(for: id)
        }
        if loadedItems.changeCount != changesBefore {
            folderContentsVersion += 1
        }
        releaseUnusedItems()
    }

    /// Drops a selected item from the selection if it stands for another photo now.
    ///
    /// Matching can find out that an item belongs to an earlier photo (decision
    /// 0017). The item then has both another place and another file. If it stayed
    /// selected, the next label would go to a photo the user didn't choose.
    private func deselect(_ item: MediaItem, ifItIsAnotherPhotoThan old: MediaItem) {
        if selection.contains(item.id),
           item.path.canonicalKey != old.path.canonicalKey,
           !KnownFile(item).isSameFile(size: old.fileSize, modifiedAt: old.modifiedAt) {
            deselectItem(item.id)
        }
    }

    /// Releases the details that weren't used for longest once there are more
    /// than `loadedItemLimit`. What is on screen, selected or still loading
    /// stays, even if that alone is more than the limit. Otherwise a cell would
    /// go blank and load again, and push out the next one.
    ///
    /// A thumbnail goes together with the details. They are what tells whether
    /// the file changed, so without them an old thumbnail could come back.
    private func releaseUnusedItems() {
        guard let loadedItems = folderContents?.loadedItems,
              loadedItems.count > loadedItemLimit else {
            return
        }
        var kept = visibleItemIDs
        kept.formUnion(pendingItemLoads)
        kept.formUnion(queuedItemLoadIDs)
        kept.formUnion(thumbnailTasks.keys)
        // What the user saw of a selected photo is what a label is for. Larger
        // selections can't be labeled.
        if selection.count <= Self.labelLimit {
            kept.formUnion(selection.itemIDs)
        } else if let selectedItemID {
            kept.insert(selectedItemID)
        }
        for id in loadedItems.release(downTo: loadedItemLimit, keeping: kept) {
            invalidateThumbnail(for: id)
        }
    }

    /// The items whose cells the grid and the filmstrip show now.
    var visibleItemIDs: Set<Int64> {
        var ids: Set<Int64> = []
        for visibleIDs in visibleItemIDsByView.values {
            ids.formUnion(visibleIDs())
        }
        return ids
    }

    /// Notes that a cell shows this item, so its details and its thumbnail are
    /// released later than others.
    func noteItemShown(_ id: Int64) {
        folderContents?.loadedItems.noteUse(of: id)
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
        for id in ids where id > 0 && canRequest(id, in: contents) {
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

    /// Reads the active item now, and the selected ones that the window has details
    /// of. It returns once they are shown, while `loadItemsIfNeeded` doesn't wait.
    func readSelectedItems(using environment: AppEnvironment) async {
        let ids = selection.itemIDs.filter {
            $0 == selectedItemID || folderContents?.loadedItems[$0] != nil
        }
        guard !ids.isEmpty else {
            return
        }
        let service = environment.getMediaItems
        let read = try? await Task.detached(priority: .userInitiated) {
            try service.execute(ids: Array(ids))
        }.value
        // Without an answer, the old details stay, and the next label is refused too.
        showReadItems(read ?? [])
    }

    /// Whether an item should be read and no read of it is running. One that
    /// can't be read isn't tried again until the folder is refreshed.
    private func canRequest(_ id: Int64, in contents: OpenFolderContents) -> Bool {
        contents.loadedItems.needsReading(id)
            && !pendingItemLoads.contains(id)
            && !unavailableItemIDs.contains(id)
    }

    private func flushQueuedItemLoads() {
        guard let environment, let contents = folderContents else {
            queuedItemLoadIDs.removeAll()
            return
        }
        let requestIDs = queuedItemLoadIDs.filter { canRequest($0, in: contents) }
        queuedItemLoadIDs.removeAll()
        guard !requestIDs.isEmpty else {
            return
        }
        let folderID = contents.folder.id
        let generation = itemLoadGeneration
        pendingItemLoads.formUnion(requestIDs)
        let service = environment.getMediaItems
        Task { @MainActor [weak self] in
            let fetched: [MediaItem]
            do {
                fetched = try await Task.detached(priority: .userInitiated) {
                    try service.execute(ids: Array(requestIDs))
                }.value
            } catch {
                guard let self, generation == self.itemLoadGeneration else {
                    return
                }
                self.pendingItemLoads.subtract(requestIDs)
                // Old details are better than none: outdated items stay as they
                // are, and are read again the next time they are shown.
                self.unavailableItemIDs.formUnion(
                    requestIDs.filter { contents.loadedItems[$0] == nil }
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
            // An item that no longer needs reading got newer details while this
            // read was running, for example a color label. Keep those.
            let requested = requestIDs.filter { current.loadedItems.needsReading($0) }
            let validFetched = fetched.filter {
                requested.contains($0.id)
                    && current.snapshot.population.includes($0, openFolder: current.folder)
            }
            let foundIDs = Set(validFetched.map(\.id))
            let goneIDs = requested.subtracting(foundIDs)
            self.unavailableItemIDs.formUnion(goneIDs)
            self.showReadItems(validFetched, removing: goneIDs)
        }
    }
}
