import CoreGraphics
import Dispatch
import Foundation
import ChidoriDomain
import ChidoriServices

/// Why a picture can't be fixed.
public enum AutomaticFixError: Error, Equatable, Sendable {
    /// The picture has parts brighter than white, which a fix would cut off.
    case highDynamicRange
    /// The photo was decoded smaller than it is, so it would give other values.
    case notFullSize
    /// The picture couldn't be drawn into memory.
    case unreadable
}

/// Takes the sample that the automatic fixes are worked out from, and applies their
/// values to the pixels of a decoded photo.
///
///     let sample = try renderer.sample(of: fullPhoto)
///     let values = AutomaticFixValues(for: switches, from: sample)
///     let fixed = renderer.applying(values, to: shownPhoto)
///
/// All of it happens in Display P3 with standard range and one byte per color, as in
/// `LargePhoto`. `LargePhotoLoader` already brings HDR photos into standard range,
/// so a fix changes the picture that the user sees and has no HDR to lose. Any other
/// decoded picture goes through `photo(from:)`, which refuses HDR.
///
/// This uses all processor cores for a moment and blocks its thread, so never call it
/// on the main thread.
public struct AutomaticFixRenderer: Sendable {
    /// How many pixels one processor core takes at a time.
    static let partSize = 1 << 18

    public init() {}

    // MARK: - Pictures from elsewhere

    /// Copies a decoded picture, such as a thumbnail, into the format that is fixed here.
    public func photo(from image: CGImage) throws(AutomaticFixError) -> LargePhoto {
        // Only these color spaces can describe anything brighter than white.
        if let space = image.colorSpace,
           CGColorSpaceUsesExtendedRange(space) || CGColorSpaceUsesITUR_2100TF(space) {
            throw .highDynamicRange
        }
        let bytesPerRow = image.width * LargePhoto.bytesPerPixel
        var pixels = Data(count: image.height * bytesPerRow)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let context = CGContext(
                      data: bytes.baseAddress,
                      width: image.width,
                      height: image.height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: space,
                      // Blue, green, red, alpha in memory, as `LargePhoto` wants it.
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                          | CGBitmapInfo.byteOrder32Little.rawValue
                  ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard isDrawn,
              let size = PixelSize(width: image.width, height: image.height),
              let photo = LargePhoto(size: size, fullSize: size, pixels: pixels) else {
            throw .unreadable
        }
        return photo
    }

    // MARK: - Sample

    /// Picks pixels from everywhere in the photo, always the same ones.
    ///
    /// Only a photo with all its pixels will do. One that was decoded for the window
    /// would give slightly different values for each size of the window.
    ///
    /// Pixels that are more than half transparent don't count: their colors are hardly
    /// seen, and few bytes are left of them.
    public func sample(of photo: LargePhoto) throws(AutomaticFixError) -> PhotoSample {
        guard photo.isFullSize else {
            throw .notFullSize
        }
        let total = photo.size.width * photo.size.height
        let count = min(total, PhotoSample.maxCount)
        // One pixel at random from each of `count` equal parts. Always taking the
        // first one could hit only the light lines of a striped shirt. The seed is
        // fixed, so the same photo always gives the same sample.
        var generator = SplitMix64(seed: 0)
        var picked: [SIMD3<UInt8>] = []
        picked.reserveCapacity(count)
        photo.pixels.withUnsafeBytes { bytes in
            for part in 0..<count {
                let start = part * total / count
                let length = (part + 1) * total / count - start
                let pixel = (start + Int(generator.next() % UInt64(length))) * LargePhoto.bytesPerPixel
                let alpha = bytes[pixel + 3]
                guard alpha >= 128 else {
                    continue
                }
                picked.append(SIMD3(
                    Self.undoingAlpha(bytes[pixel + 2], alpha),
                    Self.undoingAlpha(bytes[pixel + 1], alpha),
                    Self.undoingAlpha(bytes[pixel], alpha)
                ))
            }
        }
        guard let sample = PhotoSample(pixels: picked) else {
            preconditionFailure("A sample never takes more than its limit")
        }
        return sample
    }

    // MARK: - Applying

    /// Returns the photo with the fixes, in any size it was decoded in. Alpha stays
    /// as it is.
    public func applying(_ values: AutomaticFixValues, to photo: LargePhoto) -> LargePhoto {
        guard !values.changesNothing else {
            return photo
        }
        let curves = values.toneCurves()
        let boost = Float(values.colors?.amount ?? 0)
        let total = photo.size.width * photo.size.height
        let byteCount = total * LargePhoto.bytesPerPixel
        // `Data(count:)` would first fill the memory with zeros.
        let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        photo.pixels.withUnsafeBytes { source in
            // The compiler can't see that every core writes to a part of its own, and
            // that all are done before `concurrentPerform` returns.
            nonisolated(unsafe) let source = source
            nonisolated(unsafe) let target = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
            let parts = (total + Self.partSize - 1) / Self.partSize
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                let start = part * Self.partSize
                Self.apply(
                    curves, boost,
                    to: start..<min(start + Self.partSize, total),
                    from: source, into: target
                )
            }
        }
        let pixels = Data(bytesNoCopy: memory, count: byteCount, deallocator: .custom { memory, _ in
            memory.deallocate()
        })
        guard let fixed = LargePhoto(size: photo.size, fullSize: photo.fullSize, pixels: pixels) else {
            preconditionFailure("The fixed photo has as many bytes as the original")
        }
        return fixed
    }

    private static func apply(
        _ curves: ToneCurves,
        _ boost: Float,
        to pixels: Range<Int>,
        from source: UnsafeRawBufferPointer,
        into target: UnsafeMutableRawBufferPointer
    ) {
        // Reading arrays through buffers skips Swift's check of every index in a
        // release build. A byte can't be outside of 256 values.
        curves.red.withUnsafeBufferPointer { red in
            curves.green.withUnsafeBufferPointer { green in
                curves.blue.withUnsafeBufferPointer { blue in
                    for pixel in pixels {
                        let position = pixel * LargePhoto.bytesPerPixel
                        let alpha = source[position + 3]
                        var color = SIMD3(
                            red[Int(undoingAlpha(source[position + 2], alpha))],
                            green[Int(undoingAlpha(source[position + 1], alpha))],
                            blue[Int(undoingAlpha(source[position], alpha))]
                        )
                        if boost > 0 {
                            color = ColorBoost.boosted(color, by: boost)
                        }
                        // The 0.5 rounds, because converting to a whole number cuts off.
                        let bytes = color * Float(alpha) + 0.5
                        target[position] = UInt8(bytes.z)
                        target[position + 1] = UInt8(bytes.y)
                        target[position + 2] = UInt8(bytes.x)
                        target[position + 3] = alpha
                    }
                }
            }
        }
    }

    /// The color before it was multiplied by alpha.
    @inline(__always)
    private static func undoingAlpha(_ value: UInt8, _ alpha: UInt8) -> UInt8 {
        guard alpha != 255 else {
            return value
        }
        guard alpha != 0 else {
            return 0
        }
        return UInt8(min(255, (Int(value) * 255 + Int(alpha) / 2) / Int(alpha)))
    }
}
