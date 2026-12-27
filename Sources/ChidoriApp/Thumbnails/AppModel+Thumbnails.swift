import Foundation
import ChidoriDomain
import ChidoriServices

/// What connects `ThumbnailsInMemory` with the open folder, the window and an outage.
extension AppModel {
    /// Gives the thumbnails in memory what they need from the rest of the model. `weak`,
    /// because the model holds them.
    func connectThumbnails() {
        thumbnails.visibleItemIDs = { [weak self] in self?.visibleItemIDs ?? [] }
        thumbnails.onEnd = { [weak self] itemID, error in
            if let error {
                self?.noteFailedThumbnail(itemID, error)
            } else {
                self?.outage.triedAgain.remove(itemID)
            }
        }
    }

    /// Requests a thumbnail (`ThumbnailsInMemory.request`), unless the window is closed.
    func requestThumbnail(
        for item: MediaItem,
        priority: ThumbnailPriority = .visible,
        owner: UUID? = nil
    ) {
        if !isWindowClosed {
            thumbnails.request(item, priority: priority, owner: owner)
        }
    }

    /// Requests a thumbnail for a loaded item, using its newest details. A cell
    /// asks a moment before this runs, and in between the file may have turned
    /// out to be a different one. Details that were released since then belong to
    /// an item that is no longer shown.
    func requestThumbnail(forItemID itemID: Int64, priority: ThumbnailPriority, owner: UUID) {
        guard let item = folderContents?.loadedItems[itemID] else {
            return
        }
        requestThumbnail(for: item, priority: priority, owner: owner)
    }

    /// Drops all in-memory thumbnail state and cancels pending loads, for
    /// example when the selected folder changes.
    func clearThumbnailState() {
        releaseThumbnails()
        selection = MediaSelection()
        selectionReplacements.removeAll()
        mediaActionRevision += 1
        mediaActionError = nil
        itemLoadFlushTask?.cancel()
        itemLoadFlushTask = nil
        queuedItemLoadIDs.removeAll()
        pendingItemLoads.removeAll()
        unavailableItemIDs.removeAll()
        itemLoadGeneration += 1
        loupe = nil
        gridScrollRestore = nil
        filmstripScrollRestore = nil
        browserScrollAnchors.removeAll()
    }

    /// Releases the decoded thumbnails and stops loading more.
    func releaseThumbnails() {
        thumbnails.removeAll()
        outage.forgetThumbnails()
    }

    /// Makes failed thumbnails retryable after an explicit refresh or remount
    /// while leaving already loaded thumbnails and selection intact.
    ///
    /// The check of a folder after an outage leaves them alone: those that failed because of
    /// the outage can load again by then, and the others failed because of their photo.
    func clearUnavailableThumbnailStates() {
        guard !outage.isCheckingFolder else {
            return
        }
        thumbnails.forgetFailures()
    }
}
