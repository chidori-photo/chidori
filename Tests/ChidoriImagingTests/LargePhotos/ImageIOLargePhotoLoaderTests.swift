// Covers features/browsing/large-photos.feature.
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ChidoriImaging
import ChidoriServices

private struct NoFixture: Error {}

/// A color as three bytes, in Display P3 unless a test says otherwise.
private struct Color: Equatable, CustomStringConvertible {
    let red: Int
    let green: Int
    let blue: Int

    static let red = Color(red: 255, green: 0, blue: 0)
    static let green = Color(red: 0, green: 255, blue: 0)
    static let blue = Color(red: 0, green: 0, blue: 255)
    static let white = Color(red: 255, green: 255, blue: 255)

    var description: String { "(\(red), \(green), \(blue))" }

    /// JPEG and HEIC change colors a little.
    func isClose(to other: Color, within tolerance: Int = 12) -> Bool {
        abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
            && abs(blue - other.blue) <= tolerance
    }
}

private func makeContext(
    width: Int,
    height: Int,
    colorSpace: CFString = CGColorSpace.displayP3,
    alpha: CGImageAlphaInfo = .noneSkipLast
) throws -> CGContext {
    guard let space = CGColorSpace(name: colorSpace), let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue
    ) else {
        throw NoFixture()
    }
    return context
}

/// Four colored quarters: red and green above, blue and white below.
private func makeQuarters(
    width: Int = 400,
    height: Int = 200,
    colorSpace: CFString = CGColorSpace.displayP3
) throws -> CGImage {
    let context = try makeContext(width: width, height: height, colorSpace: colorSpace)
    let quarters: [(Int, Int, [CGFloat])] = [
        // The origin is at the bottom left.
        (0, 1, [1, 0, 0, 1]), (1, 1, [0, 1, 0, 1]), (0, 0, [0, 0, 1, 1]), (1, 0, [1, 1, 1, 1]),
    ]
    for (column, row, components) in quarters {
        guard let space = context.colorSpace,
              let color = CGColor(colorSpace: space, components: components) else {
            throw NoFixture()
        }
        context.setFillColor(color)
        context.fill(CGRect(
            x: column * width / 2, y: row * height / 2, width: width / 2, height: height / 2
        ))
    }
    guard let image = context.makeImage() else {
        throw NoFixture()
    }
    return image
}

private func encode(
    _ image: CGImage,
    as type: UTType,
    _ properties: [CFString: Any] = [:]
) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data, type.identifier as CFString, 1, nil
    ) else {
        throw NoFixture()
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw NoFixture()
    }
    return data as Data
}

private func fit(_ width: Int, _ height: Int) throws -> LargePhotoSize {
    .fit(try #require(PixelSize(width: width, height: height)))
}

extension LargePhoto {
    /// The color at a place given in parts of the width and height, from the top left.
    fileprivate func color(_ x: Double, _ y: Double) -> Color {
        let column = Int(x * Double(size.width))
        let row = Int(y * Double(size.height))
        let start = pixels.startIndex + (row * size.width + column) * 4
        return Color(
            red: Int(pixels[start + 2]), green: Int(pixels[start + 1]), blue: Int(pixels[start])
        )
    }

    /// The colors of the four quarters: top left, top right, bottom left, bottom right.
    fileprivate var quarters: [Color] {
        [color(0.25, 0.25), color(0.75, 0.25), color(0.25, 0.75), color(0.75, 0.75)]
    }
}

private func isClose(_ colors: [Color], to expected: [Color]) -> Bool {
    zip(colors, expected).allSatisfy { $0.isClose(to: $1) }
}

private let psd = UTType("com.adobe.photoshop-image")!

struct LargePhotoDecodingTests {
    private let loader = ImageIOLargePhotoLoader()

    /// The quarters as seen for each EXIF orientation, as the EXIF standard defines
    /// it by where the first row and the first column belong.
    private static let upright: [Int: [Color]] = [
        1: [.red, .green, .blue, .white],
        2: [.green, .red, .white, .blue],
        3: [.white, .blue, .green, .red],
        4: [.blue, .white, .red, .green],
        5: [.red, .blue, .green, .white],
        6: [.blue, .red, .white, .green],
        7: [.white, .green, .blue, .red],
        8: [.green, .white, .red, .blue],
    ]

    @Test(arguments: 1...8, [UTType.jpeg, .heic, .png, .tiff])
    func photosAreUpright(orientation: Int, type: UTType) throws {
        let file = try encode(
            makeQuarters(), as: type, [kCGImagePropertyOrientation: orientation]
        )
        let isTurned = orientation >= 5
        let full = PixelSize(width: isTurned ? 200 : 400, height: isTurned ? 400 : 200)
        let fitted = PixelSize(width: isTurned ? 50 : 100, height: isTurned ? 100 : 50)
        for (size, expected) in [(.full, full), (try fit(100, 100), fitted)] as [(LargePhotoSize, PixelSize?)] {
            let photo = try loader.decode(file, at: size)
            #expect(photo.size == expected)
            #expect(photo.fullSize == full)
            let colors = photo.quarters
            #expect(isClose(colors, to: try #require(Self.upright[orientation])), "\(colors)")
        }
    }

    @Test(arguments: [UTType.jpeg, .heic, .png, .gif, .tiff, psd])
    func everyFormatThatCanBeMadeHereIsDecoded(type: UTType) throws {
        // A GIF has no colors outside sRGB.
        let image = try makeQuarters(colorSpace: CGColorSpace.sRGB)
        let photo = try loader.decode(encode(image, as: type), at: .full)
        // The same colors have smaller numbers in the larger color space.
        let expected = [
            Color(red: 234, green: 51, blue: 35),
            Color(red: 117, green: 251, blue: 76),
            Color(red: 0, green: 0, blue: 245),
            Color.white,
        ]
        #expect(isClose(photo.quarters, to: expected), "\(photo.quarters)")
    }

    /// macOS can't write WebP, so this is a finished file: 17 x 17 pixels.
    @Test func webPIsDecodedUnlessItWasCutOff() throws {
        let file = try #require(Data(
            base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvEAAEEAcQERGIiP4HAA=="
        ))
        #expect(try loader.decode(file, at: .full).size == PixelSize(width: 17, height: 17))
        #expect(throws: LargePhotoError.damaged) {
            try loader.decode(file.dropLast(), at: .full)
        }
    }

    @Test(arguments: [UTType.jpeg, .heic, .png, .tiff])
    func colorsBeyondSRGBStay(type: UTType) throws {
        let photo = try loader.decode(encode(makeQuarters(), as: type), at: .full)
        #expect(photo.quarters[0].isClose(to: .red), "\(photo.quarters)")
        #expect(photo.quarters[1].isClose(to: .green), "\(photo.quarters)")
    }

    @Test func transparentPartsStayTransparent() throws {
        let context = try makeContext(width: 4, height: 4, alpha: .premultipliedLast)
        let image = try #require(context.makeImage())
        let photo = try loader.decode(encode(image, as: .png), at: .full)
        #expect(photo.pixels.allSatisfy { $0 == 0 })
    }

    /// `Data` treats less than 15 bytes specially, which can lose this pixel.
    @Test func tinyPhotoKeepsItsPixel() throws {
        let photo = try loader.decode(encode(makeQuarters(width: 2, height: 2), as: .png), at: fit(1, 2))
        #expect(photo.size == PixelSize(width: 1, height: 1))
        #expect(photo.pixels.last == 255)
    }

    /// The preview inside a camera's file is small, and would be blurry.
    @Test(arguments: [UTType.jpeg, .heic])
    func previewInsideTheFileIsntUsed(type: UTType) throws {
        let file = try encode(
            makeQuarters(width: 2_000, height: 1_000),
            as: type,
            [kCGImageDestinationEmbedThumbnail: true]
        )
        let photo = try loader.decode(file, at: fit(1_500, 1_500))
        #expect(photo.size == PixelSize(width: 1_500, height: 750))
        // Between two quarters, an enlarged preview would blend them.
        let row = 0.25
        #expect(photo.color(0.497, row).isClose(to: .red, within: 30), "\(photo.color(0.497, row))")
        #expect(photo.color(0.503, row).isClose(to: .green, within: 30), "\(photo.color(0.503, row))")
    }

    @Test(arguments: [
        (4_032, 3_024, 3_456, 2_234, 2_978, 2_234),
        (3_024, 4_032, 3_456, 2_234, 1_675, 2_234),
        (4_000, 3_000, 1_000, 750, 1_000, 750),
        (10_000, 1, 100, 100, 100, 1),
        (30, 20, 100, 100, 30, 20),
    ])
    func photosFitIntoTheBox(
        width: Int, height: Int, boxWidth: Int, boxHeight: Int, fittedWidth: Int, fittedHeight: Int
    ) throws {
        let size = try #require(PixelSize(width: width, height: height))
        let box = try #require(PixelSize(width: boxWidth, height: boxHeight))
        #expect(size.fitting(box) == PixelSize(width: fittedWidth, height: fittedHeight))
    }

    // MARK: - HDR

    /// White at a quarter, half, once and four times the brightness of ordinary white.
    @Test(arguments: [CGColorSpace.itur_2100_PQ as String, CGColorSpace.itur_2100_HLG as String])
    func hdrPhotosKeepTheirBrightParts(colorSpace: String) throws {
        let linear = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var image = CIImage.empty()
        for (index, light) in [0.25, 0.5, 1, 4].enumerated() {
            let color = try #require(CIColor(red: light, green: light, blue: light, colorSpace: linear))
            image = CIImage(color: color)
                .cropped(to: CGRect(x: index * 100, y: 0, width: 100, height: 100))
                .composited(over: image)
        }
        let space = try #require(CGColorSpace(name: colorSpace as CFString))
        let file = try CIContext().heif10Representation(of: image, colorSpace: space)
        for size in [.full, try fit(200, 200)] {
            let photo = try loader.decode(file, at: size)
            let steps = [0.125, 0.375, 0.625, 0.875].map { photo.color($0, 0.5) }
            for (darker, brighter) in zip(steps, steps.dropFirst()) {
                #expect(brighter.green >= darker.green + 20, "\(steps)")
            }
            // Gray stays gray.
            #expect(steps.allSatisfy { $0.isClose(to: Color(red: $0.green, green: $0.green, blue: $0.green)) })
        }
    }

    /// iPhones store a photo in standard range, and how much brighter each part is
    /// in HDR. Only the first belongs on the screen here.
    @Test func photoWithAGainMapShowsItsStandardRange() throws {
        let linear = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let standard = CIImage(cgImage: try makeQuarters())
        let displayP3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let bright = try #require(CIColor(red: 4, green: 4, blue: 4, colorSpace: linear))
        let file = try #require(CIContext().heifRepresentation(
            of: standard,
            format: .RGBA8,
            colorSpace: displayP3,
            options: [.hdrImage: CIImage(color: bright).cropped(to: standard.extent)]
        ))
        let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
        try #require(CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source, 0, kCGImageAuxiliaryDataTypeISOGainMap
        ) != nil)
        let photo = try loader.decode(file, at: .full)
        #expect(isClose(photo.quarters, to: [.red, .green, .blue, .white]), "\(photo.quarters)")
    }

    // MARK: - Damaged and dangerous files

    @Test(arguments: [UTType.jpeg, .heic, .png, .gif, .tiff], [0.3, 0.9, 0.99])
    func photoThatWasCutOffIsDamaged(type: UTType, part: Double) throws {
        let file = try encode(
            makeQuarters(width: 1_000, height: 1_000), as: type, [kCGImageDestinationEmbedThumbnail: true]
        )
        let count = Int(Double(file.count) * part)
        #expect(throws: LargePhotoError.damaged) {
            try loader.decode(file.prefix(count), at: .full)
        }
    }

    // Covers features/thumbnails/thumbnail-service.feature.
    @Test func thumbnailsKeepTheirColorsAndOrientationAndHaveASizeLimit() throws {
        let small = try loader.decodeThumbnail(encode(
            makeQuarters(), as: .jpeg, [kCGImagePropertyOrientation: 6]))
        #expect(small.size == PixelSize(width: 200, height: 400))
        #expect(isClose(small.quarters, to: try #require(Self.upright[6])), "\(small.quarters)")
        let large = try loader.decodeThumbnail(encode(makeQuarters(width: 4_000, height: 2_000), as: .jpeg))
        #expect(large.size == PixelSize(width: 512, height: 256))
        // Complete by its first and last bytes, but empty.
        #expect(throws: LargePhotoError.damaged) {
            try loader.decodeThumbnail(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9]))
        }
    }

    /// The file is good, so nothing may treat it as a damaged one.
    @Test func withoutMemoryForThePixelsTheFileIsntDamaged() throws {
        let file = try encode(makeQuarters(), as: .jpeg)
        let loader = ImageIOLargePhotoLoader(allocate: { _, _ in nil })
        #expect(throws: LargePhotoError.noMemory) { try loader.decode(file, at: .full) }
        #expect(throws: LargePhotoError.noMemory) { try loader.decodeThumbnail(file) }
    }

    /// The file is complete, but the decoder rejects the picture in it. ImageIO
    /// then returns an image anyway, and drawing it draws nothing.
    @Test(arguments: [LargePhotoSize.full, .fit(PixelSize(width: 100, height: 100)!)])
    func photoWhosePictureCantBeDecodedIsDamaged(size: LargePhotoSize) throws {
        var file = try encode(makeQuarters(), as: .heic)
        // Only the second half: without the headers there is no image at all.
        let picture = try #require(file.firstRange(of: Data("mdat".utf8))).upperBound..<file.endIndex
        for position in picture.lowerBound + picture.count / 2..<picture.upperBound {
            file[position] ^= 0x5A
        }
        #expect(throws: LargePhotoError.damaged) {
            try loader.decode(file, at: size)
        }
    }

    @Test(arguments: [UTType.jpeg, .heic, .png, .tiff])
    func blackPhotoIsntDamaged(type: UTType) throws {
        // New memory is black.
        let image = try #require(makeContext(width: 400, height: 200).makeImage())
        let photo = try loader.decode(encode(image, as: type), at: .full)
        #expect(photo.quarters.allSatisfy { $0.isClose(to: Color(red: 0, green: 0, blue: 0)) })
    }

    @Test func progressiveJPEGIsWholeOrDamaged() throws {
        let file = try encode(makeQuarters(), as: .jpeg, [
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true],
        ])
        #expect(try loader.decode(file, at: .full).size.width == 400)
        #expect(throws: LargePhotoError.damaged) {
            try loader.decode(file.dropLast(2), at: .full)
        }
    }

    /// Some cameras and apps append data of their own.
    @Test(arguments: [UTType.jpeg, .heic, .png])
    func dataAfterThePhotoDoesntMatter(type: UTType) throws {
        let file = try encode(makeQuarters(), as: type) + Data(repeating: 0xFF, count: 1_001)
        #expect(try loader.decode(file, at: .full).size.width == 400)
    }

    /// The size counts, not how large the photo is wanted.
    @Test func photoWithTooManyPixelsIsRefused() throws {
        let file = try encode(makeQuarters(), as: .jpeg)
        let size = try fit(10, 10)
        #expect(try ImageIOLargePhotoLoader(maxPixels: 80_000).decode(file, at: size).size.width == 10)
        #expect(throws: LargePhotoError.tooLarge) {
            try ImageIOLargePhotoLoader(maxPixels: 79_999).decode(file, at: size)
        }
    }

    /// A small file can't hold 1.6 billion pixels. ImageIO notices that by itself.
    @Test func smallFileThatClaimsBillionsOfPixelsIsDamaged() throws {
        var file = try encode(makeQuarters(), as: .jpeg)
        // The segment FF C0 holds the size: 40,000 x 40,000.
        let segment = try #require(file.firstRange(of: Data([0xFF, 0xC0])))
        file.replaceSubrange(
            segment.lowerBound + 5..<segment.lowerBound + 9, with: [0x9C, 0x40, 0x9C, 0x40]
        )
        #expect(throws: LargePhotoError.damaged) {
            try loader.decode(file, at: .full)
        }
    }
}

struct LargePhotoReadingTests {
    private let loader = ImageIOLargePhotoLoader()

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-large-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    /// A file with a hole takes no space on the disk.
    private func makeFile(_ url: URL, size: Int) throws {
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
    }

    @Test func fileOfSeveralPartsIsReadCompletelyUnlessItIsCanceled() throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent("large.jpg")
            let content = Data((0..<OriginalFile.partSize * 2 + 100).map { UInt8($0 % 251) })
            try content.write(to: url)
            #expect(try loader.readFile(atPath: url.path) { false }.data == content)

            var questions = 0
            #expect(throws: CancellationError.self) {
                try loader.readFile(atPath: url.path) {
                    questions += 1
                    return questions == 3
                }
            }
            #expect(questions == 3)
        }
    }

    /// Another photo takes its name after it was opened, or someone writes to it. In the first case, all that was
    /// read is of the file that was open. In the second, nobody knows.
    @Test(arguments: [true, false])
    func largePhotoSaysWhichFileItIsOf(isReplaced: Bool) throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent("photo.jpg")
            let other = directory.appendingPathComponent("other.jpg")
            let content = Data("photo".utf8)
            try content.write(to: url)
            try Data("another photo".utf8).write(to: other)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)

            // Asked before the file is opened, and then before its only part.
            var questions = 0
            let read = try loader.readFile(atPath: url.path) {
                questions += 1
                if questions == 2 {
                    #expect(throws: Never.self) {
                        if isReplaced {
                            try #require(rename(other.path, url.path) == 0)
                        } else {
                            let file = try FileHandle(forWritingTo: url)
                            try file.seekToEnd()
                            try file.write(contentsOf: Data("!".utf8))
                            try file.close()
                        }
                    }
                }
                return false
            }

            #expect(read.data == content)
            #expect(read.file == (isReplaced
                ? PictureSource.SeenFile(size: Int64(content.count), modifiedAt: 1_700_000_000_000) : nil))
        }
    }

    @Test func fileLargerThanAnyPhotoIsRefused() throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent("huge.jpg")
            try makeFile(url, size: ImageIOLargePhotoLoader.maxFileSize + 1)
            #expect(throws: LargePhotoError.tooLarge) {
                try loader.readFile(atPath: url.path) { false }
            }
        }
    }

    @Test func foldersAndSymlinksAreUnsupported() throws {
        try withDirectory { directory in
            let photo = directory.appendingPathComponent("photo.jpg")
            try Data("photo".utf8).write(to: photo)
            let link = directory.appendingPathComponent("link.jpg")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: photo)
            for path in [directory.path, link.path] {
                #expect(throws: LargePhotoError.unsupported) {
                    try loader.readFile(atPath: path) { false }
                }
            }
        }
    }

    @Test(.enabled(if: getuid() != 0, "root may read everything"))
    func fileWithoutPermissionIsUnreadable() throws {
        try withDirectory { directory in
            let url = directory.appendingPathComponent("locked.jpg")
            try Data("photo".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            #expect(throws: LargePhotoError.unreadable) {
                try loader.readFile(atPath: url.path) { false }
            }
        }
    }
}
