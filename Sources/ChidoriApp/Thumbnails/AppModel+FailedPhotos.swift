import SwiftUI
import ChidoriDomain
import ChidoriServices

/// Trying photos and videos again that couldn't be loaded.
extension AppModel {
    /// Those of the selected ones that chidori tried to load and couldn't. A missing photo or an
    /// unsupported file isn't among them, because nothing was read for it.
    func failedPhotos(in selection: MediaSelection) -> Set<Int64> {
        // There are far fewer of them than photos that can be selected.
        var failed = Set(thumbnails.failures.keys.filter { itemID in
            selection.contains(itemID) && folderContents?.loadedItems[itemID]?.isMissing == false
        })
        if let item = failedLargePhoto, selection.contains(item.id) {
            failed.insert(item.id)
        }
        return failed
    }

    /// The photo in Loupe view if it couldn't be loaded. A video never has a large picture.
    private var failedLargePhoto: MediaItem? {
        guard let failed = loupe?.failedItem, let item = selectedItem, item.id == failed.id,
              item.isSameFile(as: failed), item.kind == .photo, !item.isMissing else {
            return nil
        }
        return item
    }

    /// Why Try Again is off for the moment, or nil if it isn't.
    func whyTryingAgainIsOff(for photos: PhotosInMenu) -> String? {
        if photos.failedIDs.isEmpty {
            return "No selected photo has failed to load."
        }
        if isLeavingFolder {
            return whatIsOpening
        }
        let areTried = photos.failedIDs.allSatisfy { itemID in
            thumbnails.requests.running[itemID] != nil
                || itemID == failedLargePhoto?.id && outage.largePhotoLoad != nil
        }
        return areTried ? "chidori is already trying again." : nil
    }

    /// Reads each of the failed photos once more, also those out of view. What has loaded meanwhile, or is
    /// gone, is left alone. Nothing changes in the catalog.
    func tryAgain(_ photos: PhotosInMenu) {
        guard whyTryingAgainIsOff(for: photos) == nil else {
            return
        }
        let visible = visibleItemIDs
        for itemID in photos.failedIDs {
            guard thumbnails.failures[itemID] != nil, let item = folderContents?.loadedItems[itemID] else {
                continue
            }
            // Or one that takes too long again would be read once more after the next connection check.
            outage.triedAgain.insert(.thumbnail(itemID))
            thumbnails.tryAgain(item, priority: visible.contains(itemID) ? .visible : .prefetch)
        }
        if let item = failedLargePhoto, photos.failedIDs.contains(item.id) {
            loadLoupePhotoAgain()
        }
    }
}

/// Try Again for the photos that couldn't be loaded, in the context menu and in the menu bar.
struct TryAgainMenuItem: View {
    let model: AppModel
    /// Nil in the menu bar while that is closed.
    let photos: PhotosInMenu?

    var body: some View {
        Button(title) {
            if let photos {
                model.tryAgain(photos)
            }
        }
        .off(because: photos.flatMap(model.whyTryingAgainIsOff))
        .disabled(photos == nil)
    }

    /// With several selected photos, it says how many of them have failed.
    private var title: String {
        guard let photos, photos.count > 1, !photos.failedIDs.isEmpty else {
            return "Try Again"
        }
        let count = photos.failedIDs.count
        return "Try Again for \(count.formatted()) \(count == 1 ? "Photo" : "Photos")"
    }
}
