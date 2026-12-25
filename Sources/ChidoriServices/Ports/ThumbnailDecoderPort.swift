import Foundation

/// Port that turns the JPEG of a thumbnail into pixels. Only `ThumbnailDecoding` calls it.
public protocol ThumbnailDecoder: Sendable {
    /// Decodes all pixels, upright and in Display P3, so that drawing them is only copying.
    /// The result is never larger than a thumbnail can be, whatever the file says.
    ///
    /// This uses a processor core for about a millisecond, so never call it on the main
    /// thread. It throws if the file is damaged, or `noMemory`.
    func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto
}
