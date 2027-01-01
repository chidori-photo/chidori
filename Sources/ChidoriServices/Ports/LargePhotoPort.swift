import Foundation

/// A width and height in pixels, not in points. Neither is ever below 1.
public struct PixelSize: Hashable, Sendable {
    public let width: Int
    public let height: Int

    /// Returns nil unless both are at least 1, as for a view without a size yet.
    public init?(width: Int, height: Int) {
        guard width >= 1, height >= 1 else {
            return nil
        }
        self.width = width
        self.height = height
    }
}

/// How large to decode a photo.
public enum LargePhotoSize: Hashable, Sendable {
    /// As large as fits into a box, but never larger than the photo itself. Rounding
    /// can leave it a pixel smaller than the box, so draw it at its own size: scaling
    /// it by that pixel would blur it.
    case fit(PixelSize)
    /// Every pixel of the photo.
    case full
}

/// A decoded photo, upright and ready to draw.
///
/// It holds plain pixels, because types of Apple's image frameworks stay in the
/// adapters. The app makes a `CGImage` from it with `makeCGImage()`, without
/// copying the pixels.
public struct LargePhoto: Sendable {
    public static let bytesPerPixel = 4

    public let size: PixelSize
    /// The size of the whole photo when upright. The view needs it for zooming.
    public let fullSize: PixelSize
    /// Rows from top to bottom without gaps. Each pixel is one byte each of blue,
    /// green, red and alpha, in the color space Display P3, with the colors already
    /// multiplied by alpha. P3 covers everything an iPhone photo shows in standard
    /// range, and the Mac's display draws this format without converting it.
    public let pixels: Data
    /// Whether it shows the photo that the catalog knows. The pixels don't say it, so `LargePhotos` and
    /// `ThumbnailDecoding` do.
    public internal(set) var source = PictureSource.knownFile

    /// Whether this already has every pixel of the photo.
    public var isFullSize: Bool { size == fullSize }

    /// Returns nil if the number of bytes doesn't fit the size.
    public init?(size: PixelSize, fullSize: PixelSize, pixels: Data) {
        guard pixels.count == size.width * size.height * Self.bytesPerPixel else {
            return nil
        }
        self.size = size
        self.fullSize = fullSize
        self.pixels = pixels
    }
}

/// Why a photo can't be shown large.
public enum LargePhotoError: Error, Equatable, Sendable {
    /// The file isn't there, although the NAS answers.
    case missing
    /// The volume isn't mounted, or the NAS doesn't answer.
    case disconnected
    /// This file took longer than the time limit, although the NAS answers.
    case tooSlow
    /// The file can't be read for another reason, such as missing permission.
    case unreadable
    /// The file is incomplete, or its content can't be decoded.
    case damaged
    /// The file isn't in a format that chidori can show.
    case unsupported
    /// The file, or the photo in it, is larger than chidori accepts.
    case tooLarge
    /// There was no memory for the pixels, which says nothing about the file.
    case noMemory
    /// This is a video, which has no large picture: show its thumbnail.
    case showThumbnail
}

/// Port that reads a photo file and decodes it. Only `LargePhotos` calls it; a
/// view asks that service, whose comment shows how.
///
/// The two steps are separate, because only reading can stall. Both block their
/// thread, so call them through `NASReader`.
///
/// Files are never changed (system invariant S1), and what they say about
/// themselves is untrusted: both steps have limits on the memory they use.
public protocol LargePhotoLoader: Sendable {
    /// Reads a whole file. Asks `isCanceled` before each part it reads, so that a
    /// photo nobody waits for anymore stops using the connection. Says which file it has read.
    ///
    /// - Throws: `LargePhotoError`, or `CancellationError` once `isCanceled` says
    ///   so. `missing` and `unreadable` are only what macOS said: during an outage
    ///   it says so about good files too, so the caller checks the connection.
    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture

    /// Decodes the content of a file, turned upright. HDR photos are shown in
    /// standard range.
    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto
}
