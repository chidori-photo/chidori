import Foundation
import ChidoriDomain
import ChidoriServices

/// Loading and releasing the details of photos and videos in the open folder.
///
/// The folder's order is complete from the start. The details are read as cells
/// ask for them, and those not used for longest are released again, so a long
/// scroll doesn't fill the memory.
extension AppModel {
    /// Replaces the open folder or smart collection, or its order. The new revision makes the grid show the
    /// order and find the selection again.
    func setFolderContents(_ contents: OpenFolderContents?) {
        dropItemReads()
        let isAnotherFolder = contents?.source != folderContents?.source
        if isAnotherFolder {
            endFilter()
        }
        folderContents = contents
        endMediaItemActionIfPhotoIsGone()
        if isAnotherFolder {
            forgetNewPhotos()
        }
        folderSnapshotRevision += 1
        filterAgain()
    }

    /// Reads that are still running are for an earlier order or state of the folder, so
    /// their results are dropped.
    func dropItemReads() {
        itemLoadGeneration += 1
        pendingItemLoads.removeAll()
        queuedItemLoadIDs.removeAll()
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        readItemsElsewhereAgain()
    }

    /// Call it when other photos come into view. Those that weren't in its folders before, such as the
    /// photos of subfolders, can be among them.
    func readItemsElsewhereAgain() {
        if let elsewhere = folderContents?.loadedItems.takeItemsElsewhere(), !elsewhere.isEmpty {
            unavailableItemIDs.subtract(elsewhere)
        }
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
    ///
    /// With a filter, `showRefreshedFolder` does the rest.
    ///
    /// - Parameter moment: `ReplacedItems.now` from before the order was read. Nil if these are still
    ///   the photos from before, and the session is about to find out which ones there are. The caller
    ///   then calls `filterAgain`.
    func showFolderContents(_ loaded: ReadPhotos, readAfter moment: ReplacedItems.Moment?) {
        if let moment {
            replacedItems.orderWasRead(
                loaded.snapshot.itemIDs, after: moment, isOfCollection: loaded.opened.source.collectionID != nil)
        }
        if let previous = folderContents, previous.source == loaded.opened.source, isFiltering {
            showRefreshedFolder(loaded, in: previous, isBeforeOrder: moment == nil)
            return
        }
        filtering.sortRevision = sortRevision
        let loadedItems: LoadedMediaItems
        // If nobody looked into the subfolders, what is shown about them stays.
        var hasPhotosInSubfolders = loaded.hasPhotosInSubfolders
        let previousOrder = folderContents?.snapshot.itemIDs ?? []
        if let previous = folderContents, previous.source == loaded.opened.source {
            loadedItems = previous.loadedItems
            loadedItems.markAllOutdated()
            hasPhotosInSubfolders = hasPhotosInSubfolders ?? previous.hasPhotosInSubfolders
        } else {
            clearThumbnailState()
            loadedItems = LoadedMediaItems()
        }
        setFolderContents(OpenFolderContents(
            opened: loaded.opened,
            snapshot: loaded.snapshot,
            allItems: loaded.snapshot,
            filter: MediaFilter(),
            loadedItems: loadedItems,
            hasPhotosInSubfolders: hasPhotosInSubfolders
        ))
        showReadItems(loaded.items)
        updateSelection(from: previousOrder)
        replacedItems.viewShows(loaded.snapshot.itemIDs)
        if loaded.snapshot.isEmpty {
            // The large photo has left the window, and with it whatever handles G and Esc.
            loupe = nil
        }
    }

    /// Adds items just read from the catalog to the loaded ones, and drops
    /// `goneIDs`, which the catalog no longer has in this folder. A changed file
    /// also loses its thumbnail, so its cell requests a new one.
    ///
    /// Selected items that stand for another photo now are deselected. An item without a label takes
    /// over another file in its place, and matching can then move it along with that file (decision
    /// 0017). If it stayed selected, the next label would go to a photo the user didn't choose. It stays only
    /// if the user already sees this very file in its place (`decide`).
    func showReadItems(_ read: [MediaItem], removing goneIDs: Set<Int64> = []) {
        guard let loadedItems = folderContents?.loadedItems else {
            return
        }
        var replacedIDs: Set<Int64> = []
        for item in read {
            // Not only if its file changed: a labeled item goes missing and keeps its own.
            let then = seenPhotos.itemWithOtherFile(item.id).flatMap { item.isSameFile(as: $0) ? nil : $0 }
            let decision = then.map { decide(about: item, seenAs: $0) }
            // Its details may have been released since the user saw it.
            let old = loadedItems.insert(item) ?? seenPhotos.whatWasActive(item.id)
            if let old, !item.isSameFile(as: old), decision != .isWhatISee, selection.contains(item.id),
               item.isAnotherPhoto(than: old) {
                replacedIDs.insert(item.id)
            } else {
                seenPhotos.noteNewerDetails(item)
            }
            switch decision {
            case .isWhatISee: seenPhotos.countAsItIs(item.id)
            case .isElsewhere: then.map(decideSoon)
            case .isAnother:
                if seenPhotos.sawNewerFile(than: item) {
                    seenPhotos.keepNewerFile(for: item)
                } else {
                    seenPhotos.forgetOther(item.id)
                }
                replacedIDs.insert(item.id)
            case nil: break
            }
            // Until that is decided, the user still sees the other file.
            if decision != .isElsewhere, decision != nil || old.map(item.isSameFile) == false {
                thumbnails.remove(item.id)
            }
            // Not only if there was an old one: its details may have been released.
            if item.id == mediaActionItem?.id {
                endMediaItemActionIfPhotoIsGone()
            }
        }
        deselectItems(replacedIDs)
        if !unavailableItemIDs.isEmpty {
            unavailableItemIDs.subtract(read.map(\.id))
        }
        rememberChosenPhotos(among: goneIDs)
        for id in goneIDs {
            loadedItems.remove(id)
            thumbnails.remove(id)
        }
        releaseUnusedItems()
    }

    /// The same for items that a refresh may have overtaken while they were read. Returns false if one did.
    ///
    /// What the refresh brought can be newer than these. So only the others are shown, and are read once
    /// more when a cell shows them. Those whose picture showed another file aren't shown either: whether the
    /// user sees what they stand for is decided only once (`decide`), and that takes the newest details.
    ///
    /// - Parameter generation: `itemLoadGeneration` from before they were read.
    @discardableResult
    func showItems(_ read: [MediaItem], readSince generation: Int) -> Bool {
        guard generation != itemLoadGeneration, let loadedItems = folderContents?.loadedItems else {
            showReadItems(read)
            return true
        }
        let older = read.filter { loadedItems.needsReading($0.id) && !seenPhotos.sawOtherFile($0.id) }
        showReadItems(older)
        loadedItems.markOutdated(older.map(\.id))
        return false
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
        kept.formUnion(thumbnails.requests.running.keys)
        if let selectedItemID {
            kept.insert(selectedItemID)
        }
        // What the user saw of a selected photo is what a label or keyword is for.
        // Larger selections can't get one. This is a function and not a part of `kept`,
        // because copying 100,000 IDs for each page would take too long.
        let selected = selection
        let keepsSelected = selected.count <= labelLimit
        let released = loadedItems.release(
            downTo: loadedItemLimit, keeping: kept, selectionRevision: selectionRevision
        ) { keepsSelected && selected.contains($0) }
        for id in released {
            thumbnails.remove(id)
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
        thumbnails.noteShown(id)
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
    ///
    /// Where there is no answer, or it came too late, the old details stay. The next label
    /// is then refused too.
    func readSelectedItems(using environment: AppEnvironment) async {
        let ids = selection.itemIDs.filter {
            $0 == selectedItemID || folderContents?.loadedItems[$0] != nil
        }
        guard let source = folderContents?.source, !ids.isEmpty else {
            return
        }
        let generation = itemLoadGeneration
        let service = environment.getMediaItems
        let read = try? await Task.detached(priority: .userInitiated) {
            try service.execute(ids: Array(ids))
        }.value
        // While this waited, another folder may have been opened, or a refresh may have
        // brought newer details. A photo may also have left the folder.
        guard generation == itemLoadGeneration, let current = folderContents,
              current.source == source else {
            return
        }
        showReadItems((read ?? []).filter(current.includes))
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
        let source = contents.source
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
                  current.source == source else {
                return
            }
            // An item that no longer needs reading got newer details while this
            // read was running, for example a color label. Keep those.
            let requested = requestIDs.filter { current.loadedItems.needsReading($0) }
            let validFetched = fetched.filter {
                requested.contains($0.id) && current.includes($0)
            }
            let foundIDs = Set(validFetched.map(\.id))
            let goneIDs = requested.subtracting(foundIDs)
            // Its cell can still be there, and would ask again and again. But the photo can come back,
            // such as with those of subfolders. To look for it in the view would take long with
            // millions of photos.
            self.unavailableItemIDs.formUnion(goneIDs)
            current.loadedItems.noteElsewhere(goneIDs.intersection(fetched.map(\.id)))
            self.showReadItems(validFetched, removing: goneIDs)
        }
    }
}

extension MediaItem {
    /// Whether the item stands for another photo than it did, wherever it is now. A photo that was
    /// only moved, renamed or not found is still the same one.
    ///
    /// The rule for what the user gave to a photo (decision 0017, section 8): another file is another
    /// photo, also under the same name, unless its content is known to be the same.
    ///
    /// Other content with the same size and time doesn't count. An item gets that only after the user
    /// labeled it, from a twin that had been there unnoticed ("Twins" there). It is the photo that
    /// they meant.
    func isAnotherPhoto(than old: MediaItem) -> Bool {
        !KnownFile(self).isSameFile(size: old.fileSize, modifiedAt: old.modifiedAt)
            && (contentFingerprint == nil || contentFingerprint != old.contentFingerprint)
    }
}
