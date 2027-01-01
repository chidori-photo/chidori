// Covers TIFF in features/browsing/large-photos.feature.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriImaging

/// The three ways in which chidori reads a photo, each with real files: its details while
/// indexing, its thumbnail, and the large photo in Loupe view.
struct TIFFPhotoTests {
    private let decoder = ChidoriImageDecoder()
    private let loader = ImageIOLargePhotoLoader()

    /// What ImageIO writes into the file. Tests can run at the same time, so this has to be
    /// `Sendable`, and Core Graphics' own strings aren't.
    struct Sample: CustomTestStringConvertible, Sendable {
        let testDescription: String
        var bits = 8
        var space = CGColorSpace.sRGB as String
        var isLZW = false
        var isTurned = false
        var isDated = false
        /// The sizes of the pages after the first one.
        var otherPages: [(width: Int, height: Int)] = []

        static let all = [
            Sample(testDescription: "8 bits"),
            Sample(testDescription: "16 bits", bits: 16),
            Sample(testDescription: "wide colors", space: CGColorSpace.displayP3 as String),
            Sample(testDescription: "CMYK", space: CGColorSpace.genericCMYK as String),
            Sample(testDescription: "LZW", isLZW: true),
            Sample(testDescription: "turned", isTurned: true),
            Sample(testDescription: "dated", isDated: true),
            Sample(testDescription: "larger second page", otherPages: [(1_200, 600)]),
            Sample(testDescription: "smaller pages", otherPages: [(200, 100), (40, 20)]),
        ]

        var isCMYK: Bool { space == CGColorSpace.genericCMYK as String }

        var properties: [CFString: Any] {
            var properties: [CFString: Any] = [:]
            if isLZW {
                // 5 stands for LZW.
                properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5]
            }
            if isTurned {
                properties[kCGImagePropertyOrientation] = PhotoOrientation.right.rawValue
            }
            if isDated {
                properties[kCGImagePropertyExifDictionary] = [
                    kCGImagePropertyExifDateTimeOriginal: "1970:01:02 00:00:01",
                ]
            }
            return properties
        }
    }

    @Test(arguments: Sample.all)
    func tiffIsReadAndShownLikeAnyPhoto(_ sample: Sample) throws {
        let first = try makePage(width: 400, height: 200, sample, colors: Self.quarters(isCMYK: sample.isCMYK))
        let others = try sample.otherPages.map { size in
            // Black, so that it can't be mistaken for the first page.
            try makePage(width: size.width, height: size.height, sample, colors: [])
        }
        try withFile(encode([first] + others, sample.properties)) { path, file in
            #expect(try decoder.photoMetadata(atPath: path) == PhotoMetadata(
                captureDate: sample.isDated ? 86_401_000 : nil, width: 400, height: 200,
                orientation: sample.isTurned ? .right : .up
            ))

            let isTurned = sample.isTurned
            let size = PixelSize(width: isTurned ? 200 : 400, height: isTurned ? 400 : 200)
            let large = try loader.decode(file, at: .full)
            let small = try loader.decodeThumbnail(thumbnail(of: path))
            for photo in [large, small] {
                #expect(photo.size == size)
                // Top left, top right, bottom left, bottom right.
                let shown = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)].map { photo.mainColor($0, $1) }
                #expect(shown == (isTurned ? ["blue", "red", "white", "green"] : ["red", "green", "blue", "white"]))
            }
        }
    }

    /// ImageIO writes what describes the picture after it, so a file without its end has none.
    @Test(arguments: [0.1, 0.5, 0.9])
    func tiffThatWasCutOffIsDamaged(part: Double) throws {
        let page = try makePage(width: 400, height: 200, Sample(testDescription: "black"), colors: [])
        let file = try encode([page], [:])
        try expectNoPhoto(in: file.prefix(Int(Double(file.count) * part)), .damaged)
    }

    @Test func tiffWithoutAPictureIsNoPhoto() throws {
        // It says that its description starts at 0, which means that there is none.
        try expectNoPhoto(in: Data([0x49, 0x49, 42, 0, 0, 0, 0, 0]), .unsupported)
        // It has a size, but says nothing about where the picture is.
        try expectNoPhoto(in: Self.handmadeTIFF(width: 4, height: 4, picture: nil), .damaged)
        try expectNoPhoto(in: Data("This is no TIFF".utf8), .unsupported)
    }

    @Test(arguments: [40_000, 4_000_000_000])
    func tiffThatClaimsMorePixelsThanItHasIsNoPhoto(side: UInt32) throws {
        let file = Self.handmadeTIFF(width: side, height: side, picture: .plain([UInt8](repeating: 128, count: 16)))
        try expectNoPhoto(in: file, .damaged)
    }

    /// Compressed, a few bytes can stand for any number of pixels, so ImageIO believes the size.
    /// It took 3.5 GB of memory for the thumbnail of such a file with 10 billion pixels.
    @Test func tinyTIFFWithMorePixelsThanAnyPhotoIsNotDecoded() throws {
        // 150 million pixels, which is the limit, and a row more.
        let allowed = Self.handmadeTIFF(width: 15_000, height: 10_000, picture: .compressed)
        try withFile(allowed) { path, _ in
            #expect(throws: Never.self) { try thumbnail(of: path) }
        }
        let tooLarge = Self.handmadeTIFF(width: 15_000, height: 10_001, picture: .compressed)
        try withFile(tooLarge) { path, file in
            #expect(throws: ImageDecodingError.unreadable) { try thumbnail(of: path) }
            #expect(throws: LargePhotoError.tooLarge) { try loader.decode(file, at: .full) }
        }
    }

    /// ImageIO makes a JPEG small while it decodes it, so a panorama keeps its thumbnail.
    @Test func jpegWithMorePixelsThanLoupeViewShowsHasAThumbnail() throws {
        let context = try #require(CGContext(
            data: nil, width: 15_000, height: 10_001, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        try withFile(encode([#require(context.makeImage())], [:], as: .jpeg)) { path, _ in
            #expect(throws: Never.self) { try thumbnail(of: path) }
        }
    }

    // MARK: - Helpers

    private struct NoFixture: Error {}

    private func thumbnail(of path: String) throws -> Data {
        try decoder.thumbnailJPEG(atPath: path, kind: .photo, spec: .current, cancellation: ReadCancellation()).data
    }

    private func expectNoPhoto(in file: Data, _ reason: LargePhotoError) throws {
        try withFile(file) { path, file in
            // This makes it an unsupported file.
            #expect(throws: ImageDecodingError.unreadable) { try decoder.photoMetadata(atPath: path) }
            #expect(throws: ImageDecodingError.unreadable) { try thumbnail(of: path) }
            #expect(throws: reason) { try loader.decode(file, at: .full) }
        }
    }

    /// Calls `body` with the file's path and what Loupe view reads from it.
    private func withFile(_ content: Data, _ body: (String, Data) throws -> Void) throws {
        let folder = URL(filePath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/tiff-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "scan.tif")
        try content.write(to: file)
        try body(file.path, loader.readFile(atPath: file.path) { false }.data)
    }

    /// Red, green, blue and white, as the numbers of a color space.
    private static func quarters(isCMYK: Bool) -> [[CGFloat]] {
        isCMYK
            ? [[0, 1, 1, 0, 1], [1, 0, 1, 0, 1], [1, 1, 0, 0, 1], [0, 0, 0, 0, 1]]
            : [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1], [1, 1, 1, 1]]
    }

    /// A page with these colors in its quarters. Without any, it is black.
    private func makePage(width: Int, height: Int, _ sample: Sample, colors: [[CGFloat]]) throws -> CGImage {
        guard let space = CGColorSpace(name: sample.space as CFString), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: sample.bits, bytesPerRow: 0, space: space,
            bitmapInfo: (sample.isCMYK ? CGImageAlphaInfo.none : .noneSkipLast).rawValue
        ) else {
            throw NoFixture()
        }
        for (index, components) in colors.enumerated() {
            guard let color = CGColor(colorSpace: space, components: components) else {
                throw NoFixture()
            }
            context.setFillColor(color)
            // The origin is at the bottom left.
            context.fill(CGRect(
                x: index % 2 * width / 2, y: (1 - index / 2) * height / 2, width: width / 2, height: height / 2
            ))
        }
        guard let image = context.makeImage() else {
            throw NoFixture()
        }
        return image
    }

    private func encode(
        _ pages: [CGImage], _ properties: [CFString: Any], as type: UTType = .tiff
    ) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, type.identifier as CFString, pages.count, nil
        ) else {
            throw NoFixture()
        }
        for page in pages {
            CGImageDestinationAddImage(destination, page, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            throw NoFixture()
        }
        return data as Data
    }

    private enum Picture {
        case plain([UInt8])
        /// Two bytes that stand for 128 equal ones (PackBits).
        case compressed
    }

    /// A gray TIFF with any size, which ImageIO wouldn't write. The file is a header, then a
    /// list of entries, each a number that says what it is, its type, how many values it has,
    /// and the value. The picture comes last.
    private static func handmadeTIFF(width: UInt32, height: UInt32, picture: Picture?) -> Data {
        let (bytes, compression): ([UInt8], UInt32) = switch picture {
        case .plain(let bytes): (bytes, 1)
        case .compressed: ([0x81, 0x80], 32_773)
        case nil: ([], 1)
        }
        // Size, bits, compression, gray with 0 as black, colors per pixel and rows in one piece.
        var entries: [(UInt16, UInt32)] = [
            (256, width), (257, height), (258, 8), (259, compression), (262, 1), (277, 1), (278, height),
        ]
        if picture != nil {
            let start = UInt32(8 + 2 + (entries.count + 2) * 12 + 4)
            // Where the picture is, and how many bytes it has. Entries are sorted by number.
            entries.insert((273, start), at: 5)
            entries.append((279, UInt32(bytes.count)))
        }
        // The lowest byte of each number comes first.
        func little(_ value: some FixedWidthInteger) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var file = Data([0x49, 0x49, 42, 0]) + little(UInt32(8)) + little(UInt16(entries.count))
        for (number, value) in entries {
            // Type 4 is a number of four bytes.
            file += little(number) + little(UInt16(4)) + little(UInt32(1)) + little(value)
        }
        return file + little(UInt32(0)) + bytes
    }
}

private extension LargePhoto {
    /// Which color a place mostly has, given in parts of the width and height from the top left.
    /// CMYK can't show pure ones, so the numbers would differ a lot.
    func mainColor(_ x: Double, _ y: Double) -> String {
        let place = Int(y * Double(size.height)) * size.width + Int(x * Double(size.width))
        let start = pixels.startIndex + place * LargePhoto.bytesPerPixel
        let (blue, green, red) = (Int(pixels[start]), Int(pixels[start + 1]), Int(pixels[start + 2]))
        if min(red, green, blue) > 240 { return "white" }
        // Print has a blue that isn't far from gray.
        if red > max(green, blue) + 60 { return "red" }
        if green > max(red, blue) + 60 { return "green" }
        if blue > max(red, green) + 60 { return "blue" }
        return "(\(red), \(green), \(blue))"
    }
}
