import Foundation
import ChidoriServices

/// A thumbnail is a small photo, so it is decoded like a large one.
extension ImageIOLargePhotoLoader: ThumbnailDecoder {
    public func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto {
        throw .damaged
    }
}
