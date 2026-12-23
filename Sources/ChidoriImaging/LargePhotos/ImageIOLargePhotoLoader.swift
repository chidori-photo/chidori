import Foundation
import ChidoriServices

/// Reads and decodes large photos with ImageIO. Not built yet: always fails.
public struct ImageIOLargePhotoLoader: LargePhotoLoader, Sendable {
    static let maxFileSize = 256 << 20
    static let partSize = 4 << 20

    public init() {}

    init(maxPixels: Int) {}

    public func readFile(atPath path: String, isCanceled: () -> Bool) throws -> Data {
        throw LargePhotoError.tooSlow
    }

    public func decode(
        _ file: Data,
        at size: LargePhotoSize
    ) throws(LargePhotoError) -> LargePhoto {
        throw .tooSlow
    }
}

extension PixelSize {
    func fitting(_ box: PixelSize) -> PixelSize { box }
}
