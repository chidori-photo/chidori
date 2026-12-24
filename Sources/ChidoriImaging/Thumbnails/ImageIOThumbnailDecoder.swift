import Foundation
import ChidoriDomain
import ChidoriServices

/// A thumbnail is a small photo, so it is decoded like a large one: completely, and drawn
/// into memory of our own. ImageIO alone could put that off until the first drawing, which
/// happens on the main thread.
extension ImageIOLargePhotoLoader: ThumbnailDecoder {
    public func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto {
        let side = ThumbnailSpec.current.maxPixelSize
        guard let box = PixelSize(width: side, height: side) else {
            throw .damaged
        }
        return try decode(jpeg, at: .fit(box))
    }
}
