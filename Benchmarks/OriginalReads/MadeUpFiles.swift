import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Problem: Error { let what: String }

/// A photo or video that stands for one format.
struct MadeUpFile {
    let name: String
    let content: Data
    var isVideo: Bool { name.hasSuffix("mp4") }
}

enum MadeUpFiles {
    /// Photos with 12 megapixels, turned and dated, and a short video if ffmpeg is there.
    static func all() throws -> [MadeUpFile] {
        let image = try picture(width: 4_032, height: 3_024)
        var files = try [
            ("photo.jpg", UTType.jpeg), ("photo.heic", .heic), ("photo.png", .png), ("photo.tif", .tiff),
            ("photo.psd", UTType("com.adobe.photoshop-image")), ("photo.gif", .gif),
        ].compactMap { name, type in
            try type.map { MadeUpFile(name: name, content: try encode(image, as: $0)) }
        }
        let small = try encode(picture(width: 160, height: 120), as: .jpeg)
        files.insert(MadeUpFile(name: "preview.jpg", content: try withPreview(small, in: files[0].content)), at: 0)
        if let video = try video() {
            files.append(MadeUpFile(name: "video.mp4", content: video))
        }
        return files
    }

    /// Soft shapes and some noise, so that the files are about as large as those of a camera.
    private static func picture(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let memory = context.data else {
            throw Problem(what: "no picture")
        }
        let bytes = memory.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var random: UInt32 = 1
        for y in 0..<height {
            for x in 0..<width {
                random = random &* 1_664_525 &+ 1_013_904_223
                let noise = Double(random >> 28)
                for color in 0..<3 {
                    let wave = sin(Double(x * (color + 1)) / 300) * cos(Double(y) / 200)
                    bytes[(y * width + x) * 4 + color] = UInt8(110 + 90 * wave + noise)
                }
            }
        }
        guard let image = context.makeImage() else { throw Problem(what: "no picture") }
        return image
    }

    private static func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Problem(what: "can't write \(type.identifier)")
        }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.85,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"],
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Problem(what: "can't write \(type.identifier)") }
        return data as Data
    }

    /// Adds details with only a small preview, as cameras do. ImageIO writes none.
    private static func withPreview(_ small: Data, in file: Data) throws -> Data {
        func big(_ number: some FixedWidthInteger) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
        func entry(_ number: UInt16, _ value: Int) -> Data {
            // Type 4 is a number of four bytes, of which there is one.
            big(number) + big(UInt16(4)) + big(UInt32(1)) + big(UInt32(value))
        }
        // An empty first list at 8, then the one of the preview at 14, which starts at 44.
        let details = Data("Exif\0\0MM".utf8) + big(UInt16(42)) + big(UInt32(8))
            + big(UInt16(0)) + big(UInt32(14))
            + big(UInt16(2)) + entry(0x0201, 44) + entry(0x0202, small.count) + big(UInt32(0)) + small
        guard details.count < 65_000 else { throw Problem(what: "the preview is too large") }
        return file.prefix(2) + Data([0xFF, 0xE1]) + big(UInt16(details.count + 2)) + details + file.dropFirst(2)
    }

    private static func video() throws -> Data? {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else {
            print("ffmpeg isn't installed, so there is no video.")
            return nil
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "chidori-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(filePath: ffmpeg)
        process.arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc=size=640x480:rate=25:duration=4", "-c:v", "mpeg4", file.path,
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem(what: "ffmpeg made no video") }
        return try Data(contentsOf: file)
    }
}

/// ImageIO with the file's path, as chidori did it until #1004. It maps the file into memory, so
/// never use it with an original.
enum ByPath {
    static func details(of path: String) -> Bool {
        source(path).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } != nil
    }

    static func thumbnail(of path: String) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: spec.maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let data = NSMutableData()
        guard let image = source(path).flatMap({ CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: spec.jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func source(_ path: String) -> CGImageSource? {
        CGImageSourceCreateWithURL(
            URL(filePath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
}
