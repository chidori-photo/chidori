// Covers features/indexing/unchanged-status-time.feature.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriImaging

/// Compares what chidori gets from a photo with what ImageIO says when it opens the file itself,
/// as it did until #1004.
struct SameAsByPathTests {
    @Test(arguments: PhotoFile.all)
    func photoHasTheSameDetailsAndThumbnail(_ photo: PhotoFile) throws {
        try withFolder { folder in
            let file = folder.appending(path: "photo.\(photo.ending)")
            let content = try photo.content()
            #expect(content.count > 3 * 131_072, "larger than the first part, by far")
            try content.write(to: file)
            let decoder = ChidoriImageDecoder()

            let expected = try #require(ByPath.details(of: file))
            #expect(expected.orientation == .right || !photo.isTurned)
            #expect(expected.captureDate == (photo.isDated ? 1_577_934_245_000 : nil))
            #expect(try decoder.photoMetadata(atPath: file.path) == expected)

            let thumbnail = try #require(ByPath.thumbnail(of: file))
            #expect(try decoder.thumbnailJPEG(
                atPath: file.path, kind: .photo, spec: .current, cancellation: ReadCancellation()
            ).data == thumbnail)
        }
    }

    /// A file that was cut off has no details, or those of its start, just like before.
    @Test(arguments: PhotoFile.all, [0.02, 0.5, 0.95])
    func cutOffPhotoIsReadAsBefore(_ photo: PhotoFile, part: Double) throws {
        try withFolder { folder in
            let file = folder.appending(path: "photo.\(photo.ending)")
            let content = try photo.content()
            try content.prefix(Int(Double(content.count) * part)).write(to: file)
            let decoder = ChidoriImageDecoder()

            // Any error that says something else than that there is no picture in it ends the test.
            let details = try orNil { try decoder.photoMetadata(atPath: file.path) }
            #expect(details == ByPath.details(of: file))
            let thumbnail = try orNil {
                try decoder.thumbnailJPEG(
                    atPath: file.path, kind: .photo, spec: .current, cancellation: ReadCancellation()).data
            }
            let before = ByPath.thumbnail(of: file)
            // Half of the file still has the preview.
            let hasPicture = !["heic", "heif"].contains(photo.ending) || photo.hasPreview && part >= 0.5
            if #unavailable(macOS 27.4), !hasPicture {
                // ImageIO of macOS 27.0 makes a picture all the same, one by path and another by
                // descriptor, whether 2% of the file are left or 95%. So neither comes from the file.
                // In macOS 27.4 it says that there is none. Until then, only whether there is one can
                // be compared, and its size.
                #expect(try thumbnail.map(size) == before.map(size))
            } else {
                #expect(thumbnail == before)
            }
        }
    }

    /// The width and height of a JPEG.
    private func size(_ jpeg: Data) throws -> [Int] {
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return [picture.width, picture.height]
    }

    private func orNil<Value>(_ read: () throws -> Value) throws -> Value? {
        do {
            return try read()
        } catch ImageDecodingError.unreadable, LargePhotoError.damaged, LargePhotoError.unsupported {
            return nil
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "chidori-by-path-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }
}

/// ImageIO with the file's path. Only tests may do that, on the Mac's own disk.
private enum ByPath {
    static func source(_ file: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func details(of file: URL) -> PhotoMetadata? {
        guard let source = source(file),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return try? PhotoMetadata(
            captureDate: (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                .flatMap(ImageIOPhotoMetadataReader.parseEXIFDate),
            width: width, height: height,
            orientation: (properties[kCGImagePropertyOrientation] as? Int).flatMap(PhotoOrientation.init(rawValue:)))
    }

    static func thumbnail(of file: URL) -> Data? {
        let spec = ThumbnailSpec.current
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: spec.maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let data = NSMutableData()
        guard let source = source(file),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: spec.jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
