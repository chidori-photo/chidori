import AppKit
import ChidoriServices

/// A thumbnail whose pixels are ready, so that showing it doesn't keep the main thread busy.
///
/// A class, so the grid, the filmstrip and Loupe view share one picture, and comparing two
/// states of a cell doesn't look at any pixels: two are equal only if they are the same
/// object.
final class DecodedThumbnail: Equatable, Sendable {
    let photo: LargePhoto
    /// Uses the pixels of `photo` without copying them.
    let cgImage: CGImage
    /// For AppKit's views. `lazy` makes it when the first cell needs it. Unlike the pixels,
    /// an `NSImage` can change, so it stays on the main thread.
    @MainActor private(set) lazy var image = NSImage(cgImage: cgImage, size: .zero)

    /// What the picture takes in memory, which is about ten times as much as its file.
    var byteCount: Int64 { Int64(photo.pixels.count) }

    init?(_ photo: LargePhoto) {
        guard let cgImage = photo.makeCGImage() else {
            return nil
        }
        self.photo = photo
        self.cgImage = cgImage
    }

    static func == (one: DecodedThumbnail, other: DecodedThumbnail) -> Bool {
        one === other
    }
}
