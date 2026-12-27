import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices

/// Generates still-image thumbnails with ImageIO (decision 0011).
struct ImageIOThumbnailGenerator: Sendable {
    func thumbnailJPEG(atPath path: String, spec: ThumbnailSpec) throws -> Data {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            throw ImageDecodingError.unreadable
        }
        guard !Self.isTooLargeTIFF(source) else {
            throw ImageDecodingError.unreadable
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: spec.maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            throw ImageDecodingError.unreadable
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw ImageDecodingError.unreadable
        }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: spec.jpegQuality,
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageDecodingError.unreadable
        }
        let result = data as Data
        guard Self.isJPEG(result) else {
            throw ImageDecodingError.unreadable
        }
        return result
    }

    /// Whether the file is a TIFF that claims more pixels than Loupe view shows of any photo.
    ///
    /// The size is only a number in the file. Compressed, a few bytes can stand for any number
    /// of pixels, and ImageIO believes them: a file of 148 bytes that claimed 10 billion took
    /// 3.5 GB of memory. The type comes from the content, whatever the file is called.
    private static func isTooLargeTIFF(_ source: CGImageSource) -> Bool {
        guard CGImageSourceGetType(source) as String? == UTType.tiff.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            // Without a size, ImageIO makes no thumbnail.
            return false
        }
        // The product of two numbers from a file may not fit into an `Int`.
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return overflow || pixels > ImageIOLargePhotoLoader.defaultMaxPixels
    }

    static func isJPEG(_ data: Data) -> Bool {
        guard data.count >= 3 else {
            return false
        }
        let start = data.startIndex
        return data[start] == 0xFF && data[start + 1] == 0xD8 && data[start + 2] == 0xFF
    }
}
