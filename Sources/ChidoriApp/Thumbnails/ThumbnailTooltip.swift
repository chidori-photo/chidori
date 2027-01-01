import ChidoriDomain
import ChidoriServices

/// What the tooltip of a thumbnail says: the name, and below it why the photo can't be shown and
/// what helps, or that it is still loading (The Thumbnail Tooltip Rule in docs/design/grid.md).
///
/// Everything in it is known already. Nothing is put together before the mouse rests on a photo.
enum ThumbnailTooltip {
    /// - Parameters:
    ///   - isNameShown: Whether all of the name can be read above the photo.
    ///   - problem: What `problem(with:_:failure:)` says.
    /// - Returns: An empty text if there is nothing to say. macOS shows no tooltip then.
    static func text(name: String, isNameShown: Bool, problem: String?) -> String {
        if let problem {
            return "\(name)\n\(problem)"
        }
        return isNameShown ? "" : name
    }

    /// Why there is no thumbnail, or why it is pale, and what helps. Nil if nothing is wrong.
    ///
    /// - Parameter failure: Why the thumbnail couldn't be loaded, if it is unavailable.
    static func problem(with item: MediaItem, _ state: ThumbnailState?, failure: ThumbnailFailure?) -> String? {
        if item.isMissing {
            return LoupeText.message(for: .missing)
        }
        if item.kind == .unsupported {
            return LoupeText.message(for: .unsupported)
        }
        guard state == .unavailable else {
            return nil
        }
        return LoupeText.message(for: failure ?? .photo(.unreadable))
    }

    /// For a photo or video that the user has waited for long.
    ///
    /// - Parameter kind: Nil if it isn't known yet.
    static func stillLoading(_ kind: MediaKind?) -> String {
        kind == .video ? "The video is still loading." : "The photo is still loading."
    }

    /// For a photo whose name and kind aren't known.
    static let detailsUnavailable = "chidori couldn't read the details of this photo or video."
}

/// Why a thumbnail couldn't be loaded. `LoupeText` has the words for each.
enum ThumbnailFailure: Hashable {
    /// As for the large photo.
    case photo(LargePhotoError)
    /// A video without the tool that makes its thumbnail.
    case noFFmpeg

    init(_ error: any Error) {
        self = switch error {
        case ImageDecodingError.toolUnavailable: .noFFmpeg
        case let reason as LargePhotoError: .photo(reason)
        case ThumbnailServiceError.volumeUnavailable: .photo(.disconnected)
        case NASReadError.timedOut, ImageDecodingError.timedOut: .photo(.tooSlow)
        case ImageDecodingError.unsupported: .photo(.unsupported)
        // As in Loupe view, also for an error of the catalog.
        default: .photo(.unreadable)
        }
    }
}
