/// Some pixels of a photo, from which the automatic fixes are worked out.
///
/// It has a fixed limit, so a photo with 48 megapixels needs no more memory or time
/// here than one with 1. Pixels rather than histograms, because Auto White Balance
/// and Auto Colors need to know which red, green and blue belong together.
///
/// The colors are in Display P3, one byte each, not multiplied by alpha. `SIMD3` is
/// Swift's type for three numbers that are calculated with together: here x is red,
/// y is green and z is blue.
public struct PhotoSample: Equatable, Sendable {
    /// Enough that half a percent of it is still more than 300 pixels.
    public static let maxCount = 65_536

    public let pixels: [SIMD3<UInt8>]

    /// Returns nil for more pixels than `maxCount`. None at all is fine, as for a
    /// completely transparent picture.
    public init?(pixels: [SIMD3<UInt8>]) {
        guard pixels.count <= Self.maxCount else {
            return nil
        }
        self.pixels = pixels
    }
}
