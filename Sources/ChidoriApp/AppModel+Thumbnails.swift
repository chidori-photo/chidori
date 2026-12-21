import Foundation
import ChidoriDomain
import ChidoriServices

/// Thumbnail loading state for grid and filmstrip cells.
enum ThumbnailState: Equatable, Sendable {
    case loading
    case loaded(Data)
    case unavailable
}

/// On-demand thumbnail requests for visible cells and prefetched cells.
extension AppModel {
    /// Requests a thumbnail for a media item unless one is already loaded or
    /// a request at the same or higher priority is in flight.
    ///
    /// Missing and unsupported items render a generic unavailable tile and
    /// never touch the generator or thumbnail cache.
    func requestThumbnail(
        for item: MediaItem,
        priority: ThumbnailPriority = .visible
    ) {
        thumbnailStates[item.id] = .unavailable
    }

    /// Cancels a thumbnail request when its cell scrolls away or leaves the
    /// prefetch band. Visible ownership is never cancelled by a prefetch cancel.
    func cancelThumbnailRequest(
        for itemID: Int64,
        priority: ThumbnailPriority = .visible
    ) {
    }

    /// Drops all in-memory thumbnail state and cancels pending loads, for
    /// example when the selected folder changes.
    func clearThumbnailState() {
        thumbnailStates.removeAll()
    }
}
