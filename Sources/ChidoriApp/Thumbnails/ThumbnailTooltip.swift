import ChidoriDomain
import ChidoriServices

/// What the tooltip of a thumbnail says: the name, and below it why the photo can't be shown and
/// what helps, or that it is still loading (The Thumbnail Tooltip Rule in docs/design/grid.md).
///
/// Everything in it is known already. Nothing is put together before the mouse rests on a photo.
enum ThumbnailTooltip {
    /// - Parameters:
    ///   - isNameShown: Whether all of the name can be read below the photo.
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
    static func problem(with item: MediaItem, _ state: ThumbnailState?, failure: (any Error)?) -> String? {
        if item.isMissing {
            return text(for: .missing)
        }
        if item.kind == .unsupported {
            return text(for: .unsupported)
        }
        guard state == .unavailable else {
            return nil
        }
        if failure as? ImageDecodingError == .toolUnavailable {
            return "FFmpeg, which chidori needs for videos, is missing. Install it with Homebrew, then choose Check for Changes."
        }
        return text(for: failure.map(reason) ?? .unreadable)
    }

    /// For a photo or video that the user has waited for long.
    ///
    /// - Parameter kind: Nil if it isn't known yet.
    static func stillLoading(_ kind: MediaKind?) -> String {
        kind == .video ? "The video is still loading." : "The photo is still loading."
    }

    /// For a photo whose name and kind aren't known.
    static let detailsUnavailable = "chidori couldn't read the details of this photo or video."

    /// The reason in the words of Loupe view, and what helps.
    private static func text(for reason: LargePhotoError) -> String? {
        [LoupeText.message(for: reason), help(for: reason)].compactMap(\.self).joined(separator: " ")
    }

    private static func reason(for failure: any Error) -> LargePhotoError {
        switch failure {
        case let reason as LargePhotoError: reason
        case ThumbnailServiceError.volumeUnavailable: .disconnected
        case NASReadError.timedOut, ImageDecodingError.timedOut: .tooSlow
        case ImageDecodingError.unsupported: .unsupported
        // As in Loupe view, also for an error of the catalog.
        default: .unreadable
        }
    }

    private static func help(for reason: LargePhotoError) -> String? {
        switch reason {
        case .missing: "Put it back, then choose Check for Changes."
        // `AppModel.recover` sees to that.
        case .disconnected: "chidori tries again by itself."
        case .tooSlow, .unreadable, .noMemory: "Choose Check for Changes to try again."
        case .damaged, .unsupported, .tooLarge, .showThumbnail: nil
        }
    }
}
