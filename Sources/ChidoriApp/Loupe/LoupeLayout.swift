import CoreGraphics
import ChidoriDomain
import ChidoriServices

/// How large Loupe view draws a photo.
///
/// The photo's size is known before the photo is loaded, from what indexing read. So
/// the thumbnail already has the size and place of the sharp photo, and nothing jumps
/// when that arrives.
enum LoupeLayout {
    /// What is left of the space for the photo, inside the frame that shows the keyboard
    /// focus.
    static func photoArea(in space: CGSize) -> CGSize {
        CGSize(width: max(0, space.width - 2 * KeyboardFrame.width), height: max(0, space.height - 2 * KeyboardFrame.width))
    }

    /// The size of the whole photo when upright. For a photo, the catalog has
    /// the size as stored in the file, for a video the upright one already.
    static func fullSize(of item: MediaItem) -> PixelSize? {
        switch item.metadata {
        case .photo(let photo):
            // From 5 on, EXIF turns the photo by 90 degrees.
            let isTurned = (photo.orientation?.rawValue ?? 1) >= 5
            return PixelSize(
                width: (isTurned ? photo.height : photo.width) ?? 0,
                height: (isTurned ? photo.width : photo.height) ?? 0
            )
        case .video(let video):
            return PixelSize(width: video.width ?? 0, height: video.height ?? 0)
        case .unsupported:
            return nil
        }
    }

    /// How many pixels of the display one pixel of a photo gets when the whole photo is shown.
    static func fittingFactor(full: PixelSize, area: CGSize, scale: CGFloat, enlarges: Bool) -> CGFloat {
        min(
            enlarges ? .infinity : 1,
            area.width / (CGFloat(full.width) / scale), area.height / (CGFloat(full.height) / scale)
        )
    }

    /// The size in points to draw a photo with.
    ///
    /// - Parameters:
    ///   - full: The size of the whole photo.
    ///   - loaded: The size of the photo in memory. It can differ by a pixel from what
    ///     this works out, and scaling it by that pixel would blur it.
    ///   - area: The view's size in points.
    ///   - scale: How many pixels the display has per point.
    ///   - enlarges: Whether a photo that is smaller than the view is enlarged to fit it.
    static func size(
        full: PixelSize, loaded: PixelSize?, area: CGSize, scale: CGFloat, level: ZoomLevel, enlarges: Bool
    ) -> CGSize {
        let factor = level.factor ?? fittingFactor(full: full, area: area, scale: scale, enlarges: enlarges)
        let fitted = CGSize(width: CGFloat(full.width) / scale * factor, height: CGFloat(full.height) / scale * factor)
        if level == .fit, let loaded {
            let own = CGSize(width: CGFloat(loaded.width) / scale, height: CGFloat(loaded.height) / scale)
            if abs(own.width - fitted.width) * scale <= 1.5, abs(own.height - fitted.height) * scale <= 1.5 {
                return own
            }
        }
        return fitted
    }

    /// A thumbnail whose photo has no known size fills the area.
    static func size(ofThumbnail thumbnail: CGSize, area: CGSize) -> CGSize {
        guard thumbnail.width > 0, thumbnail.height > 0 else {
            return .zero
        }
        let factor = min(area.width / thumbnail.width, area.height / thumbnail.height)
        return CGSize(width: thumbnail.width * factor, height: thumbnail.height * factor)
    }
}
