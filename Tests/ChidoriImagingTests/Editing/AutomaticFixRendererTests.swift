// Covers features/editing/automatic-fixes.feature.
import CoreGraphics
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriImaging
import ChidoriServices

private struct NoFixture: Error {}

/// Red, green, blue and alpha as bytes. The colors aren't multiplied by alpha.
private typealias Pixel = SIMD4<UInt8>

private func makePhoto(
    _ width: Int,
    _ height: Int,
    fullSize: PixelSize? = nil,
    _ color: (_ x: Int, _ y: Int) -> SIMD4<UInt8>
) throws -> LargePhoto {
    var bytes = Data(capacity: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let color = color(x, y)
            func multiplied(_ value: UInt8) -> UInt8 {
                UInt8((Int(value) * Int(color.w) + 127) / 255)
            }
            bytes.append(contentsOf: [
                multiplied(color.z), multiplied(color.y), multiplied(color.x), color.w,
            ])
        }
    }
    let size = try #require(PixelSize(width: width, height: height))
    return try #require(LargePhoto(size: size, fullSize: fullSize ?? size, pixels: bytes))
}

/// The bytes in memory: blue, green, red and alpha.
private func stored(_ photo: LargePhoto, _ index: Int) -> [UInt8] {
    let start = photo.pixels.startIndex + index * 4
    return [UInt8](photo.pixels[start..<start + 4])
}

private let everySwitch: [AutomaticFixSwitches] = [false, true].flatMap { whiteBalance in
    [nil, .levels, .contrast].flatMap { stretch in
        [false, true].map { colors in
            AutomaticFixSwitches(whiteBalance: whiteBalance, stretch: stretch, colors: colors)
        }
    }
}
private let allFixes = AutomaticFixSwitches(whiteBalance: true, stretch: .levels, colors: true)

private func fix(_ photo: LargePhoto, _ switches: AutomaticFixSwitches) throws -> LargePhoto {
    let renderer = AutomaticFixRenderer()
    let values = AutomaticFixValues(for: switches, from: try renderer.sample(of: photo))
    return renderer.applying(values, to: photo)
}

@Suite struct AutomaticFixSampleTests {
    private let renderer = AutomaticFixRenderer()

    @Test func aLargePhotoGivesASampleOfFixedSizeFromEverywhere() throws {
        // Two thirds dark, with a light strip at the bottom.
        let photo = try makePhoto(600, 300) { _, y in
            y < 200 ? Pixel(10, 20, 30, 255) : Pixel(200, 210, 220, 255)
        }
        let sample = try renderer.sample(of: photo)
        #expect(sample.pixels.count == PhotoSample.maxCount)
        let dark = sample.pixels.count { $0 == SIMD3(10, 20, 30) }
        let light = sample.pixels.count { $0 == SIMD3(200, 210, 220) }
        #expect(dark + light == sample.pixels.count)
        #expect(abs(Double(light) / Double(sample.pixels.count) - 1.0 / 3) < 0.01)
    }

    @Test func thePhotoAlwaysGivesTheSameSample() throws {
        let photo = try makePhoto(512, 256) { x, y in Pixel(UInt8(x % 256), UInt8(y), 0, 255) }
        #expect(try renderer.sample(of: photo) == renderer.sample(of: photo))
    }

    @Test func aSmallPhotoIsSampledCompletely() throws {
        let photo = try makePhoto(16, 16) { x, y in Pixel(UInt8(y * 16 + x), 0, 0, 255) }
        #expect(try renderer.sample(of: photo).pixels.map(\.x) == Array(0...255))
    }

    /// Every fourth pixel is light, and the sample takes every fourth or so.
    @Test func stripesCountAsOftenAsTheyAre() throws {
        let photo = try makePhoto(1024, 256) { x, _ in
            x % 4 == 0 ? Pixel(255, 255, 255, 255) : Pixel(0, 0, 0, 255)
        }
        let sample = try renderer.sample(of: photo)
        let light = Double(sample.pixels.count { $0.x == 255 }) / Double(sample.pixels.count)
        #expect(abs(light - 0.25) < 0.02)
    }

    @Test func colorsThatNobodySeesDontCount() throws {
        let photo = try makePhoto(30, 10) { x, _ in
            switch x {
            case 0..<10: Pixel(200, 100, 50, 0)
            case 10..<20: Pixel(200, 100, 50, 127)
            default: Pixel(200, 100, 50, 200)
            }
        }
        let sample = try renderer.sample(of: photo)
        #expect(sample.pixels.count == 100)
        // Without the alpha that they were multiplied by.
        let isClose = sample.pixels.allSatisfy { color in
            abs(Int(color.x) - 200) <= 1 && abs(Int(color.y) - 100) <= 1 && abs(Int(color.z) - 50) <= 1
        }
        #expect(isClose)
    }

    @Test func aPhotoDecodedSmallerIsRefused() throws {
        let photo = try makePhoto(10, 10, fullSize: PixelSize(width: 100, height: 100)) { _, _ in
            Pixel(9, 9, 9, 255)
        }
        #expect(throws: AutomaticFixError.notFullSize) { try renderer.sample(of: photo) }
    }
}

@Suite struct AutomaticFixRenderingTests {
    private let renderer = AutomaticFixRenderer()

    @Test func theValuesReachTheRightColorsOfEveryPixel() throws {
        // More than one part, so that the last pixels are another core's work.
        let photo = try makePhoto(700, 400) { _, _ in Pixel(153, 102, 51, 255) }
        #expect(700 * 400 > AutomaticFixRenderer.partSize)
        let values = AutomaticFixValues(
            whiteBalance: WhiteBalance(red: 0.8, green: 1, blue: 1.25),
            stretch: .levels(
                .full,
                try #require(ToneRange(black: 0.1, white: 0.9)),
                try #require(ToneRange(black: 0, white: 0.8))
            )
        )
        let fixed = renderer.applying(values, to: photo)
        // Red 0.6 becomes 0.48 / 0.88. Green 0.4 becomes 0.3 / 0.8. Blue 0.2 becomes
        // 0.25 / 1.05, and that divided by 0.8.
        let expected: [UInt8] = [76, 96, 139, 255]
        #expect((0..<700 * 400).allSatisfy { stored(fixed, $0) == expected })
        #expect(fixed.size == photo.size)
    }

    @Test func theColorBoostIsApplied() throws {
        let photo = try makePhoto(1, 1) { _, _ in Pixel(153, 128, 115, 255) }
        let values = AutomaticFixValues(colors: ColorBoost(amount: 1))
        // The gray is 132.7, and colors move away from it by 1.85 times as much.
        #expect(stored(renderer.applying(values, to: photo), 0) == [100, 124, 170, 255])
    }

    @Test func aColorCastBecomesNeutral() throws {
        let photo = try makePhoto(256, 20) { x, _ in
            Pixel(UInt8(x), UInt8(Double(x) * 0.93), UInt8(Double(x) * 0.86), 255)
        }
        let fixed = try fix(photo, AutomaticFixSwitches(whiteBalance: true))
        func spread(_ photo: LargePhoto) -> Int {
            let bytes = stored(photo, 128).dropLast()
            return Int(bytes.max() ?? 0) - Int(bytes.min() ?? 0)
        }
        #expect(spread(photo) >= 17)
        #expect(spread(fixed) <= 5)
    }

    @Test func aSunsetStaysTheSame() throws {
        let photo = try makePhoto(50, 100) { _, y in Pixel(UInt8(80 + y), UInt8(20 + y), 40, 255) }
        #expect(try fix(photo, AutomaticFixSwitches(whiteBalance: true)).pixels == photo.pixels)
    }

    @Test func aGrayRampStaysGrayAndInOrder() throws {
        // From dark gray to light gray, so that there is something to stretch.
        let photo = try makePhoto(200, 4) { x, _ in
            Pixel(UInt8(x + 20), UInt8(x + 20), UInt8(x + 20), 255)
        }
        for switches in everySwitch {
            let fixed = try fix(photo, switches)
            let row = (0..<200).map { stored(fixed, $0) }
            #expect(row.allSatisfy { $0[0] == $0[1] && $0[1] == $0[2] })
            #expect(zip(row, row.dropFirst()).allSatisfy { $0[0] <= $1[0] })
            #expect((fixed.pixels != photo.pixels) == (switches.stretch != nil))
        }
    }

    @Test func alphaIsKept() throws {
        let photo = try makePhoto(256, 40) { x, y in
            Pixel(UInt8(60 + 3 * y), UInt8(50 + 3 * y), UInt8(40 + 3 * y), UInt8(x))
        }
        let fixed = try fix(photo, allFixes)
        #expect(fixed.pixels != photo.pixels)
        for index in 0..<256 * 40 {
            let pixel = stored(fixed, index)
            #expect(pixel[3] == UInt8(index % 256))
            // Multiplied colors can't be larger than their alpha.
            #expect(pixel.allSatisfy { $0 <= pixel[3] })
        }
        // Half-transparent pixels get the same colors as opaque ones.
        for y in 0..<40 {
            let opaque = stored(fixed, y * 256 + 255)
            let half = stored(fixed, y * 256 + 128)
            for (opaque, half) in zip(opaque, half) {
                #expect(abs(Double(opaque) * 128 / 255 - Double(half)) <= 1.5)
            }
        }
    }

    @Test(arguments: [
        ("a single pixel", 1, Pixel(120, 80, 60, 255)),
        ("one color", 30, Pixel(120, 110, 100, 255)),
        ("completely transparent", 30, Pixel(200, 0, 0, 0)),
    ])
    func somePicturesStayAsTheyAre(name: String, side: Int, color: SIMD4<UInt8>) throws {
        let photo = try makePhoto(side, side) { _, _ in color }
        for switches in everySwitch {
            #expect(try fix(photo, switches).pixels == photo.pixels, "\(name)")
        }
    }

    /// A smaller version, such as a thumbnail, gets the values of the whole photo.
    @Test func savedValuesFixAnySize() throws {
        let photo = try makePhoto(8, 8, fullSize: PixelSize(width: 80, height: 80)) { _, _ in
            Pixel(100, 100, 100, 255)
        }
        let values = AutomaticFixValues(stretch: .contrast(try #require(ToneRange(black: 0.1, white: 0.9))))
        let fixed = renderer.applying(values, to: photo)
        #expect(stored(fixed, 0) == [93, 93, 93, 255])
        #expect(fixed.fullSize == photo.fullSize)
    }
}

@Suite struct AutomaticFixPictureTests {
    private let renderer = AutomaticFixRenderer()

    /// Fills the left half with a color.
    private func makeImage(
        _ colorSpace: CFString,
        bits: Int = 8,
        info: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue,
        _ components: [CGFloat]
    ) throws -> CGImage {
        guard let space = CGColorSpace(name: colorSpace),
              let context = CGContext(
                  data: nil, width: 4, height: 2, bitsPerComponent: bits, bytesPerRow: 0,
                  space: space, bitmapInfo: info
              ),
              let color = CGColor(colorSpace: space, components: components) else {
            throw NoFixture()
        }
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        guard let image = context.makeImage() else {
            throw NoFixture()
        }
        return image
    }

    @Test func aDecodedPictureIsConvertedToDisplayP3() throws {
        let photo = try renderer.photo(from: makeImage(CGColorSpace.sRGB, [1, 0, 0, 1]))
        #expect(photo.isFullSize)
        // The strongest red of sRGB is less than the strongest of Display P3.
        for (value, expected) in zip(stored(photo, 0), [35, 51, 234, 255]) {
            #expect(abs(Int(value) - expected) <= 1)
        }
        #expect(stored(photo, 3) == [0, 0, 0, 0])
    }

    @Test(arguments: [
        CGColorSpace.extendedLinearDisplayP3 as String, CGColorSpace.itur_2100_PQ as String,
        CGColorSpace.itur_2100_HLG as String,
    ])
    func hdrPicturesAreRefused(colorSpace: String) throws {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let image = try makeImage(colorSpace as CFString, bits: 16, info: info, [1, 1, 1, 1])
        #expect(throws: AutomaticFixError.highDynamicRange) { try renderer.photo(from: image) }
    }
}
