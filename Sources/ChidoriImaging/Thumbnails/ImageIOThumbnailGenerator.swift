import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices

/// Generates still-image thumbnails with ImageIO (decision 0011).
struct ImageIOThumbnailGenerator: Sendable {
    /// Without a small preview at its start, a photo is needed completely. Up to this size it is
    /// then read in one go. For a larger one it is worth finding out step by step what ImageIO
    /// looks at: of a PSD, that is only the picture that shows all layers together.
    static let largestReadInOneGo = 16 << 20

    /// Throws `CancellationError` once `cancellation` says so: before each part that is read, and
    /// before ImageIO starts anew. ImageIO itself can't be stopped.
    func thumbnailJPEG(atPath path: String, spec: ThumbnailSpec, cancellation: ReadCancellation) throws -> Data {
        let result: Data?
        do {
            let photo = try PartlyReadPhoto(path: path) { cancellation.isCanceled }
            result = try photo.look(readingAllUpTo: Self.largestReadInOneGo) {
                Self.thumbnailJPEG(from: $0, spec: spec)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The caller finds out whether the NAS is gone.
            throw ImageDecodingError.unreadable
        }
        guard let result else {
            throw ImageDecodingError.unreadable
        }
        return result
    }

    /// Returns nil if ImageIO can't make one.
    private static func thumbnailJPEG(from source: CGImageSource?, spec: ThumbnailSpec) -> Data? {
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: spec.maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source, !isTooLargeTIFF(source), let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            return nil
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: spec.jpegQuality,
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        let result = data as Data
        return isJPEG(result) ? result : nil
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
