import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriImaging
import ChidoriServices

struct BenchError: Error {
    let message: String
}

/// Measures how long large photos take (docs/benchmarks/large-photos.md), with
/// synthetic photos in a temporary folder:
///
/// 1. decoding, as large as the display and with all pixels;
/// 2. in how many pieces ImageIO reads a file it gets by path, and what that costs
///    with a delay per read, against reading the file in one go.
@main
struct LargePhotoBench {
    /// The display of a 16-inch MacBook Pro.
    static let display = PixelSize(width: 3_456, height: 2_234)!
    /// One round trip to the NAS over Wi-Fi (docs/benchmarks/index-reads.md).
    static let delay: useconds_t = 7_000
    static let rounds = 7

    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-large-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for (name, width, height) in [("12 MP", 4_032, 3_024), ("48 MP", 8_064, 6_048)] {
            let image = try makeImage(width: width, height: height)
            for type in [UTType.jpeg, .heic] {
                let file = try encode(image, as: type)
                let url = directory.appendingPathComponent("photo.\(type.preferredFilenameExtension ?? "")")
                try file.write(to: url)
                print("\n\(name) \(type.identifier), \(format(Double(file.count) / 1e6)) MB")
                try measureDecoding(file)
                try measureReading(url, size: file.count)
            }
        }
    }

    // MARK: - Decoding

    static func measureDecoding(_ file: Data) throws {
        let loader = ImageIOLargePhotoLoader()
        for (name, size) in [("fit", LargePhotoSize.fit(display)), ("full", .full)] {
            var photo: LargePhoto?
            let times = try (0..<rounds).map { _ in
                try milliseconds { photo = try loader.decode(file, at: size) }
            }
            guard let photo else { throw BenchError(message: "no photo") }
            print("  decode \(name) \(photo.size.width) x \(photo.size.height): "
                + "median \(format(median(times))) ms, slowest \(format(times.max() ?? 0)) ms, "
                + "\(format(Double(photo.pixels.count) / 1e6)) MB in memory")
        }
    }

    // MARK: - Reading

    static func measureReading(_ url: URL, size: Int) throws {
        // Reading by path: ImageIO maps the file, so macOS reads it page by page
        // when decoding touches it. Each of these waits for the file system.
        try dropFromCache(url, size: size)
        let before = pageIns()
        try decodeByPath(url)
        let pieces = max(1, pageIns() - before)
        print("  by path: \(pieces) waits for the file, \(format(Double(size) / Double(pieces) / 1_024)) KB each")

        let loader = ImageIOLargePhotoLoader()
        let inOneGo = try (0..<rounds).map { _ in
            try milliseconds {
                // `isCanceled` is asked once before opening, and before each part.
                var isOpen = false
                let file = try loader.readFile(atPath: url.path) {
                    if isOpen { usleep(delay) }
                    isOpen = true
                    return false
                }
                _ = try loader.decode(file.data, at: .fit(display))
            }
        }
        let file = try Data(contentsOf: url)
        let piecemeal = try (0..<2).map { _ in
            try milliseconds {
                for _ in 0..<pieces { usleep(delay) }
                _ = try loader.decode(file, at: .fit(display))
            }
        }
        print("  with \(delay / 1_000) ms per read: in one go \(format(median(inOneGo))) ms, "
            + "in \(pieces) pieces \(format(median(piecemeal))) ms")
    }

    static func decodeByPath(_ url: URL) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: display.height,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil else {
            throw BenchError(message: "can't decode by path")
        }
    }

    /// Makes macOS forget the file's content, so that it has to be read again.
    static func dropFromCache(_ url: URL, size: Int) throws {
        let descriptor = open(url.path, O_RDWR)
        guard descriptor >= 0 else { throw BenchError(message: "open") }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0,
              let memory = mmap(nil, size, PROT_READ, MAP_SHARED, descriptor, 0),
              memory != MAP_FAILED else {
            throw BenchError(message: "mmap")
        }
        msync(memory, size, MS_INVALIDATE)
        munmap(memory, size)
    }

    static func pageIns() -> Int {
        var info = task_events_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_events_info>.size / MemoryLayout<integer_t>.size
        )
        withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                _ = task_info(mach_task_self_, task_flavor_t(TASK_EVENTS_INFO), $0, &count)
            }
        }
        return Int(info.pageins)
    }

    // MARK: - Synthetic photos

    /// Smooth colors, edges and noise, so that files are about as large as an iPhone's.
    static func makeImage(width: Int, height: Int) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw BenchError(message: "context")
        }
        var random: UInt32 = 1
        for y in 0..<height {
            for x in 0..<width {
                random = random &* 1_664_525 &+ 1_013_904_223
                let noise = Int(random >> 28)
                let start = (y * width + x) * 4
                pixels[start] = UInt8(x * 230 / width + noise)
                pixels[start + 1] = UInt8(y * 230 / height + noise)
                pixels[start + 2] = UInt8((x / 40 + y / 40) % 2 * 200 + noise)
            }
        }
        guard let image = context.makeImage() else { throw BenchError(message: "image") }
        return image
    }

    static func encode(_ image: CGImage, as type: UTType) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, type.identifier as CFString, 1, nil
        ) else {
            throw BenchError(message: "destination")
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw BenchError(message: "encode") }
        return data as Data
    }

    // MARK: - Numbers

    static func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try body()
        return (ContinuousClock.now - start) / .milliseconds(1)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    static func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
