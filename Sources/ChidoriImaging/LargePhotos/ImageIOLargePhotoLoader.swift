import CoreGraphics
import Darwin
import Foundation
import ImageIO
import ChidoriServices

/// Reads and decodes large photos with ImageIO.
public struct ImageIOLargePhotoLoader: LargePhotoLoader, Sendable {
    /// iPhone photos stay far below this, also with 48 megapixels.
    static let maxFileSize = 256 << 20
    /// An iPhone panorama has about 63 megapixels. Decoding one with 150 uses about
    /// 600 MB for a moment, or twice that with 16 bits per color.
    static let defaultMaxPixels = 150_000_000
    /// How much to read before asking again whether the photo is still needed. Most
    /// photos take one or two parts, so that round trips to the NAS hardly count
    /// (docs/benchmarks/large-photos.md).
    static let partSize = 4 << 20

    /// `calloc` or a stand-in for it: gets a number of rows and the bytes in each, and returns
    /// memory full of zeros, or nil if there is none.
    typealias Allocator = @Sendable (Int, Int) -> UnsafeMutableRawPointer?

    private let maxPixels: Int
    private let allocate: Allocator

    public init() {
        self.init(maxPixels: Self.defaultMaxPixels)
    }

    /// For tests, which can't make a file with that many pixels quickly, or use up all memory.
    init(maxPixels: Int = defaultMaxPixels, allocate: @escaping Allocator = { calloc($0, $1) }) {
        self.maxPixels = maxPixels
        self.allocate = allocate
    }

    // MARK: - Reading

    /// Reads the file itself instead of giving ImageIO its path. ImageIO would map
    /// the file into memory: macOS then reads it in small pieces while decoding,
    /// that can't be canceled, and if the NAS disconnects meanwhile, there is no
    /// error to handle but a signal that ends the app.
    public func readFile(atPath path: String, isCanceled: () -> Bool) throws -> Data {
        guard !isCanceled() else {
            throw CancellationError()
        }
        // `O_NONBLOCK` keeps opening a FIFO from waiting for a writer.
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            throw Self.error(errno)
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw Self.error(errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw LargePhotoError.unsupported
        }
        guard info.st_size <= Self.maxFileSize else {
            throw LargePhotoError.tooLarge
        }
        let size = Int(info.st_size)
        guard size > 0 else {
            return Data()
        }
        // `Data(count:)` would first fill the memory with zeros.
        guard let memory = malloc(size) else {
            throw LargePhotoError.tooLarge
        }
        var isHandedOver = false
        defer {
            if !isHandedOver {
                free(memory)
            }
        }
        var position = 0
        while position < size {
            guard !isCanceled() else {
                throw CancellationError()
            }
            let count = pread(
                descriptor, memory + position, min(Self.partSize, size - position), off_t(position)
            )
            if count < 0, errno == EINTR {
                continue
            }
            guard count >= 0 else {
                throw Self.error(errno)
            }
            guard count > 0 else {
                // The file became shorter meanwhile.
                break
            }
            position += count
        }
        isHandedOver = true
        return Self.data(owning: memory, count: position)
    }

    /// Hands memory over to a `Data` without copying it. Fill the memory first and
    /// don't use it afterwards: `Data` keeps up to 14 bytes inside itself, so it
    /// copies those and frees the memory at once.
    private static func data(owning memory: UnsafeMutableRawPointer, count: Int) -> Data {
        Data(bytesNoCopy: memory, count: count, deallocator: .free)
    }

    private static func error(_ code: Int32) -> LargePhotoError {
        switch code {
        case ENOENT, ENOTDIR: .missing
        // These two always mean an outage (decision 0016).
        case ENOTCONN, ETIMEDOUT: .disconnected
        // `O_NOFOLLOW` found a symlink. chidori never follows them.
        case ELOOP: .unsupported
        default: .unreadable
        }
    }

    // MARK: - Decoding

    public func decode(
        _ file: Data,
        at size: LargePhotoSize
    ) throws(LargePhotoError) -> LargePhoto {
        guard !file.isEmpty else {
            throw .damaged
        }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(file as CFData, sourceOptions),
              CGImageSourceGetType(source) != nil else {
            throw .unsupported
        }
        guard ImageFileEnd.isPresent(in: file) else {
            throw .damaged
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let fullSize = try uprightSize(of: source, index)
        let target: PixelSize = switch size {
        case .full: fullSize
        case .fit(let box): fullSize.fitting(box)
        }
        // ImageIO calls every smaller version of a photo a thumbnail. `Always`
        // makes it from the photo: the small preview inside the file would be
        // blurry. `WithTransform` turns it upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(target.width, target.height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw .damaged
        }
        return try draw(image, fullSize: fullSize)
    }

    /// Checks the size that the file claims before anything is decoded.
    private func uprightSize(
        of source: CGImageSource,
        _ index: Int
    ) throws(LargePhotoError) -> PixelSize {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw .damaged
        }
        // Orientations 5 to 8 lie on their side.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let isTurned = (5...8).contains(orientation)
        guard let size = PixelSize(
            width: isTurned ? height : width,
            height: isTurned ? width : height
        ) else {
            throw .damaged
        }
        let (pixels, overflow) = size.width.multipliedReportingOverflow(by: size.height)
        guard !overflow, pixels <= maxPixels else {
            throw .tooLarge
        }
        return size
    }

    /// Draws the photo into memory of our own, which converts its colors to Display
    /// P3 and brings HDR photos into standard range.
    private func draw(
        _ image: CGImage,
        fullSize: PixelSize
    ) throws(LargePhotoError) -> LargePhoto {
        let bytesPerRow = image.width * LargePhoto.bytesPerPixel
        guard let size = PixelSize(width: image.width, height: image.height) else {
            throw .damaged
        }
        let memory = allocate(size.height, bytesPerRow)
        guard let memory, let colorSpace = CGColorSpace(name: CGColorSpace.displayP3), let context = CGContext(
            data: memory,
            width: size.width,
            height: size.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            // On this Mac's processor, "first" and "little" together mean the order
            // blue, green, red, alpha in memory.
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            // Does nothing for nil.
            free(memory)
            throw .noMemory
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        // Also takes over the memory if there is no photo in the end.
        let pixels = Self.data(owning: memory, count: size.height * bytesPerRow)
        // If the decoder rejects a HEIC, ImageIO returns an image anyway, and drawing
        // it silently draws nothing. An opaque photo makes every pixel opaque, also a
        // black one, so a transparent pixel means that nothing was drawn.
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard !isOpaque || pixels[pixels.startIndex + LargePhoto.bytesPerPixel - 1] != 0 else {
            throw .damaged
        }
        guard let photo = LargePhoto(size: size, fullSize: fullSize, pixels: pixels) else {
            throw .damaged
        }
        return photo
    }
}

extension PixelSize {
    /// The largest size with the same proportions that fits into `box`, or this size
    /// if it already fits. It rounds down, so it can't end up larger than the box.
    func fitting(_ box: PixelSize) -> PixelSize {
        guard width > box.width || height > box.height else {
            return self
        }
        let isLimitedByWidth = width * box.height >= height * box.width
        let fitted = isLimitedByWidth
            ? PixelSize(width: box.width, height: max(1, height * box.width / width))
            : PixelSize(width: max(1, width * box.height / height), height: box.height)
        return fitted ?? self
    }
}
