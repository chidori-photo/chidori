import Foundation

/// Refuses a log with a change that isn't in the snapshot, or with a line that can't be read.
///
/// LightCraft writes each change into `catalog.log`, and from time to time all of them into the
/// snapshot. If it is stopped in between, the log still has changes that the snapshot has too;
/// their numbers tell. Repeating the newer ones here would need all of LightCraft's rules for
/// about 40 kinds of changes.
func checkLog(_ log: MappedFile, lastInSnapshot: UInt64) throws {
    let newer = try log.data.withUnsafeBytes { bytes in
        var newer = 0
        var line = 0
        var start = 0
        while start < bytes.count, let base = bytes.baseAddress {
            let end = memchr(base + start, Int32(UInt8(ascii: "\n")), bytes.count - start)
                .map { UnsafeRawPointer($0) - base } ?? bytes.count
            line += 1
            let range = start..<end
            start = end + 1
            // LightCraft skips these too.
            if bytes[range].allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\t") }) { continue }
            guard let number = try? changeNumber(ofLine: range, in: bytes) else {
                throw LibraryRefusal.unreadableLogLine(line)
            }
            if number > lastInSnapshot { newer += 1 }
        }
        return newer
    }
    guard newer == 0 else { throw LibraryRefusal.changesAfterSnapshot(newer) }
}

/// The number of the change in a line such as `{"seq":5,"crc":123,"op":{…}}`, or `nil` if the
/// checksum doesn't fit the change.
private func changeNumber(ofLine range: Range<Int>, in bytes: UnsafeRawBufferPointer) throws -> UInt64? {
    var reader = JSONReader(bytes, in: range, file: LibraryFile.log)
    var number: UInt64 = 0
    var checksum: UInt32 = 0
    var change = 0..<0
    // LightCraft couldn't read a line with a second `seq`, which could hide a newer change.
    try reader.members(.logLine) { reader, key in
        switch key {
        case "seq": number = try reader.integer()
        case "crc": checksum = try reader.integer()
        default: change = try reader.range()
        }
    }
    try reader.finish()
    return checksum == crc32(UnsafeRawBufferPointer(rebasing: bytes[change])) ? number : nil
}
