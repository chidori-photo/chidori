import CoreGraphics
import ChidoriServices

/// Where a photo is in the square of its cell, before and after its thumbnail is there.
enum ThumbnailArea {
    /// The middle of the square, as large as a photo of this shape fits into it.
    ///
    /// - Parameter shape: Nil if nobody knows it, or for a symbol. Then it is all of the square.
    static func area(of shape: PixelSize?, in square: CGRect) -> CGRect {
        guard let shape else {
            return square
        }
        let (width, height) = (CGFloat(shape.width), CGFloat(shape.height))
        let scale = min(square.width / width, square.height / height)
        return square.insetBy(dx: (square.width - width * scale) / 2, dy: (square.height - height * scale) / 2)
    }

    /// The shape of a photo whose thumbnail is there.
    ///
    /// A thumbnail has whole pixels, so its shape is a little different from the photo's. That could
    /// move the badges by a point when it arrives, so they stay with the shape from before. If the
    /// catalog has quite another one, the thumbnail is right, because it is what the user sees.
    static func shape(ofThumbnail thumbnail: PixelSize, photo: PixelSize?) -> PixelSize {
        guard let photo else {
            return thumbnail
        }
        let scale = Double(max(thumbnail.width, thumbnail.height)) / Double(max(photo.width, photo.height))
        let isSame = abs(Double(photo.width) * scale - Double(thumbnail.width)) <= 1.5
            && abs(Double(photo.height) * scale - Double(thumbnail.height)) <= 1.5
        return isSame ? photo : thumbnail
    }
}
