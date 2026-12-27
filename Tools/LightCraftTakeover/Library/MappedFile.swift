import Foundation
import zlib

/// The checksum that LightCraft stores for each segment and each line of its log.
func crc32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    UInt32(crc32_z(0, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count))
}
