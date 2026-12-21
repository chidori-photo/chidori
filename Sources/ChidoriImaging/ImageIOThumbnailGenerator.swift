import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices

/// Generates still-image thumbnails with ImageIO (decision 0011).
struct ImageIOThumbnailGenerator: Sendable {
    let render: @Sendable (String, ThumbnailSpec) throws -> Data

    init() {
        self.render = { try Self.renderJPEG(atPath: $0, spec: $1) }
    }

    init(render: @escaping @Sendable (String, ThumbnailSpec) throws -> Data) {
        self.render = render
    }

    func thumbnailJPEG(atPath path: String, spec: ThumbnailSpec) throws -> Data {
        try render(path, spec)
    }

    private static func renderJPEG(atPath path: String, spec: ThumbnailSpec) throws -> Data {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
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

    static func isJPEG(_ data: Data) -> Bool {
        guard data.count >= 3 else {
            return false
        }
        let start = data.startIndex
        return data[start] == 0xFF && data[start + 1] == 0xD8 && data[start + 2] == 0xFF
    }
}
