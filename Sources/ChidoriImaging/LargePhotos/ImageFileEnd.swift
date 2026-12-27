import Darwin
import Foundation

/// Checks whether a photo file has its end. ImageIO doesn't say when a file was cut
/// off, for example while it was being copied: it reports success and leaves the
/// rest of the photo gray.
///
/// Knows JPEG, HEIC, PNG and WebP. ImageIO itself refuses a cut-off GIF, and a cut-off TIFF
/// if what describes the picture comes after it. For PSD, other TIFFs and anything else this
/// returns true, because they are rare in the library.
enum ImageFileEnd {
    static func isPresent(in file: Data) -> Bool {
        file.withUnsafeBytes { bytes in
            if bytes.starts(with: [0xFF, 0xD8]) {
                return hasJPEGEnd(bytes)
            }
            if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                return hasPNGEnd(bytes)
            }
            if hasName("ftyp", at: 4, in: bytes) {
                return hasHEICData(bytes)
            }
            if hasName("RIFF", at: 0, in: bytes), let size = number(at: 4, in: bytes) {
                // The only one of them that stores its lowest byte first.
                return Int(UInt32(size).byteSwapped) + 8 <= bytes.count
            }
            return true
        }
    }

    /// Goes from marker to marker, which is a byte FF and one that says what follows,
    /// up to "end of image". Skipping the metadata matters, because the small preview
    /// in it is a JPEG with an end of its own.
    private static func hasJPEGEnd(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let start = bytes.baseAddress else {
            return false
        }
        var position = 2
        while position < bytes.count,
              let found = memchr(start + position, 0xFF, bytes.count - position) {
            position = start.distance(to: UnsafeRawPointer(found)) + 1
            guard position < bytes.count else {
                return false
            }
            switch bytes[position] {
            case 0xD9:
                return true
            case 0xFF:
                // Padding: this FF may start the marker.
                break
            case 0x00, 0x01, 0xD0...0xD8:
                // Part of the pixels, or a marker without content.
                position += 1
            default:
                guard position + 2 < bytes.count else {
                    return false
                }
                position += 1 + max(2, Int(bytes[position + 1]) << 8 | Int(bytes[position + 2]))
            }
        }
        return false
    }

    /// PNG is a list of chunks: length, name, content and checksum. The last one is
    /// called IEND.
    private static func hasPNGEnd(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var position = 8
        while let length = number(at: position, in: bytes), position + length + 12 <= bytes.count {
            if hasName("IEND", at: position + 4, in: bytes) {
                return true
            }
            position += length + 12
        }
        return false
    }

    /// HEIC is a list of boxes: length, name and content. The pixels are in `mdat`.
    /// Whatever follows them doesn't matter.
    private static func hasHEICData(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var position = 0
        while var length = number(at: position, in: bytes) {
            let isPixels = hasName("mdat", at: position + 4, in: bytes)
            if length == 0 {
                // The box goes on to the end of the file.
                return isPixels
            }
            if length == 1 {
                // The real length follows the name, in eight bytes. No file that was
                // read completely needs the upper four.
                guard number(at: position + 8, in: bytes) == 0,
                      let long = number(at: position + 12, in: bytes) else {
                    return false
                }
                length = long
            }
            guard length >= 8, position + length <= bytes.count else {
                return false
            }
            if isPixels {
                return true
            }
            position += length
        }
        return false
    }

    /// Reads four bytes, the highest first, or returns nil after the end.
    private static func number(at position: Int, in bytes: UnsafeRawBufferPointer) -> Int? {
        guard position + 4 <= bytes.count else {
            return nil
        }
        return Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt32.self)))
    }

    private static func hasName(
        _ name: StaticString,
        at position: Int,
        in bytes: UnsafeRawBufferPointer
    ) -> Bool {
        let count = name.utf8CodeUnitCount
        guard position + count <= bytes.count, let start = bytes.baseAddress else {
            return false
        }
        return memcmp(start + position, name.utf8Start, count) == 0
    }
}
