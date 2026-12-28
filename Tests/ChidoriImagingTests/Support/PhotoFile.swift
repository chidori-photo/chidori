import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// A made-up photo in one of the formats that chidori reads. It is full of noise, so that its
/// file is large, and the same each time.
struct PhotoFile: CustomTestStringConvertible, Sendable {
    let testDescription: String
    let ending: String
    /// Nil for WebP, which ImageIO can't write.
    var type: UTType?
    var pictures = 1
    var hasPreview = false
    /// Whether ImageIO tells how the photo is turned after it wrote that into the file.
    var isTurned = true
    var isDated = true
    /// Changes what ImageIO wrote.
    var change: @Sendable (Data) throws -> Data = { $0 }

    static let jpeg = PhotoFile(testDescription: "JPEG", ending: "jpg", type: .jpeg)
    static let jpegWithPreview = PhotoFile(
        testDescription: "JPEG with a preview", ending: "jpg", type: .jpeg, change: { try jpegWithPreview($0) })
    static let webP = PhotoFile(testDescription: "WebP, details at the end", ending: "webp", change: { _ in
        try webPWithDetailsAtItsEnd()
    })

    static let all = [
        jpeg, jpegWithPreview,
        PhotoFile(testDescription: "JPEG, long details", ending: "jpg", type: .jpeg) { file in
            let file = try jpegWithPreview(file)
            // Five blocks that programs may add, each as long as possible, before all others.
            let block = Data([0xFF, 0xEF, 0xFD, 0xEA]) + Data(repeating: 1, count: 65_000)
            return file.prefix(2) + (0..<5).reduce(into: Data()) { data, _ in data += block } + file.dropFirst(2)
        },
        PhotoFile(testDescription: "PNG", ending: "png", type: .png),
        // ImageIO doesn't look behind the picture, and neither does chidori.
        PhotoFile(
            testDescription: "PNG, details at the end", ending: "png", type: .png, isTurned: false, isDated: false,
            change: { try pngWithDetailsAtItsEnd($0) }),
        PhotoFile(testDescription: "HEIC", ending: "heic", type: .heic),
        PhotoFile(testDescription: "HEIC with a preview", ending: "heic", type: .heic, hasPreview: true),
        // The ending decides that it is a photo, and the content how it is read.
        PhotoFile(testDescription: "AVIF", ending: "heif", type: UTType("public.avif"), isTurned: false),
        PhotoFile(testDescription: "PNG with a wrong ending", ending: "jpg", type: .png),
        PhotoFile(testDescription: "TIFF", ending: "tif", type: .tiff),
        PhotoFile(testDescription: "TIFF with pages", ending: "tiff", type: .tiff, pictures: 3),
        PhotoFile(testDescription: "PSD", ending: "psd", type: UTType("com.adobe.photoshop-image")),
        PhotoFile(testDescription: "GIF", ending: "gif", type: .gif, isTurned: false),
        PhotoFile(testDescription: "animated GIF", ending: "gif", type: .gif, pictures: 3, isTurned: false),
        webP,
    ]

    struct NoFixture: Error {}

    func content() throws -> Data {
        guard let type else {
            return try change(Data())
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, type.identifier as CFString, pictures, nil
        ) else {
            throw NoFixture()
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"],
            kCGImageDestinationEmbedThumbnail: hasPreview,
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ]
        for number in 0..<pictures {
            let picture = try Self.noise(width: 1_000, height: 800, seed: UInt64(number + 1))
            CGImageDestinationAddImage(destination, picture, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            throw NoFixture()
        }
        return try change(data as Data)
    }

    private static func noise(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let memory = context.data else {
            throw NoFixture()
        }
        // The numbers of Marsaglia's xorshift generator, eight bytes each.
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        let words = memory.bindMemory(to: UInt64.self, capacity: width * height / 2)
        for index in 0..<width * height / 2 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            words[index] = state
        }
        guard let image = context.makeImage() else {
            throw NoFixture()
        }
        return image
    }

    /// Puts a small preview into the details of a JPEG, as cameras do. ImageIO writes none.
    private static func jpegWithPreview(_ file: Data) throws -> Data {
        let small = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(small, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw NoFixture()
        }
        CGImageDestinationAddImage(destination, try noise(width: 160, height: 128, seed: 99), nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NoFixture()
        }
        func big(_ number: some FixedWidthInteger) -> Data { withUnsafeBytes(of: number.bigEndian) { Data($0) } }
        /// A list of entries: what it is, its type (2 is text, 3 a short number, 4 a long one), how
        /// many values it has, and the value or where it is. The place of the next list comes last.
        func list(_ entries: [(UInt16, UInt16, UInt32, UInt32)], next: UInt32 = 0) -> Data {
            entries.reduce(into: big(UInt16(entries.count))) { list, entry in
                // A short number is in the first half of the four bytes.
                let value = entry.1 == 3 ? entry.3 << 16 : entry.3
                list += big(entry.0) + big(entry.1) + big(entry.2) + big(value)
            } + big(next)
        }
        // The lists start at 8, 38 and 76, the date at 56 and the preview at 118.
        let details = Data("MM".utf8) + big(UInt16(42)) + big(UInt32(8))
            + list([(0x0112, 3, 1, 6), (0x8769, 4, 1, 38)], next: 76)
            + list([(0x9003, 2, 20, 56)]) + Data("2020:01:02 03:04:05\0".utf8)
            + list([(0x0103, 3, 1, 6), (0x0201, 4, 1, 118), (0x0202, 4, 1, UInt32(small.count))])
            + (small as Data)
        let block = Data("Exif\0\0".utf8) + details

        // Leaves out the details that ImageIO wrote. Each block says how long it is.
        var kept = Data()
        var rest = file.dropFirst(2)
        while rest.count > 4, rest[rest.startIndex + 1] != 0xDA {
            let length = 2 + Int(rest[rest.startIndex + 2]) << 8 + Int(rest[rest.startIndex + 3])
            if rest[rest.startIndex + 1] != 0xE1 {
                kept += rest.prefix(length)
            }
            rest = rest.dropFirst(length)
        }
        return file.prefix(2) + Data([0xFF, 0xE1]) + big(UInt16(block.count + 2)) + block + kept + rest
    }

    /// A list of chunks: length, name, content and checksum. This moves the details behind the picture.
    private static func pngWithDetailsAtItsEnd(_ file: Data) throws -> Data {
        var (first, details) = (file.prefix(8), Data())
        var rest = file.dropFirst(8)
        while rest.count >= 12 {
            let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            let name = String(decoding: rest.dropFirst(4).prefix(4), as: UTF8.self)
            let chunk = rest.prefix(length + 12)
            rest = rest.dropFirst(length + 12)
            switch name {
            case "eXIf", "iTXt": details += chunk
            case "IEND": return first + details + chunk
            default: first += chunk
            }
        }
        throw NoFixture()
    }

    /// A tiny WebP of 8 × 6 pixels, turned and dated, that `cwebp` and `exiftool` made. This puts
    /// a chunk that no program knows between its picture and its details.
    private static func webPWithDetailsAtItsEnd() throws -> Data {
        let text = """
            UklGRvQAAABXRUJQVlA4WAoAAAAIAAAABwAABQAAVlA4IEoAAABwAwCdASoIAAYAAUAmJagCdLcA\
            lgH8A/ADFAP0A9/8D0QCteAA/vp3sZmXDex/6tPiRL/5afEiX/5aF/y0L/5Kq4IhyttUEpHYAEVY\
            SUaEAAAATU0AKgAAABBFeGlmTWV0YQADARIAAwAAAAEABgAAAhMAAwAAAAEAAQAAh2kABAAAAAEA\
            AAA6AAAAAAAEkAAABwAAAAQwMjMykAMAAgAAABQAAABwkQEABwAAAAQBAgMAoAEAAwAAAAH//wAA\
            AAAAADIwMjA6MDE6MDIgMDM6MDQ6MDUA
            """
        guard let file = Data(base64Encoded: text),
              let details = file.range(of: Data("EXIF".utf8), in: 100..<file.count) else {
            throw NoFixture()
        }
        func little(_ number: Int) -> Data { withUnsafeBytes(of: UInt32(number).littleEndian) { Data($0) } }
        let unknown = Data("junk".utf8) + little(600_000) + Data(repeating: 7, count: 600_000)
        let content = file[8..<details.lowerBound] + unknown + file[details.lowerBound...]
        return Data("RIFF".utf8) + little(content.count) + content
    }
}
