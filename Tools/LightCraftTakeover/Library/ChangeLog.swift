import Foundation

/// Reads `catalog.log`, and calls `body` for each change that isn't in the snapshot yet.
///
/// LightCraft writes each change into the log, and only from time to time all of them into the
/// snapshot. After it was closed, the log of a large library can still have 2,000. If it is stopped
/// right after writing a snapshot, the log also has changes that the snapshot has; their numbers tell.
///
/// Anything that can't be read is refused, also a last line that was cut off. LightCraft leaves
/// that out, and removes it from the file when it opens the library. The checksums don't cover the
/// numbers, so these have to follow each other and lead up to the snapshot at least.
func readLog(
    _ log: MappedFile, after sequence: UInt64, _ body: (Change, _ line: Int) throws -> Void
) throws {
    try log.data.withUnsafeBytes { bytes in
        var last: UInt64?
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
            guard let (number, place) = try? readLine(range, in: bytes) else { throw LibraryRefusal.unreadableLogLine(line) }
            // Old ones too: another build has written what isn't known here.
            var reader = JSONReader(bytes, in: place, file: log.name)
            let change = try readChange(&reader)
            guard number > 0, last.map({ number - 1 == $0 }) ?? (number - 1 <= sequence) else {
                throw LibraryRefusal.missingChange(beforeLine: line)
            }
            last = number
            if number > sequence { try body(change, line) }
        }
        if let last, last < sequence { throw LibraryRefusal.missingChange(beforeLine: line + 1) }
    }
}

/// The number of the change in a line such as `{"seq":5,"crc":123,"op":{…}}`, and the place of the
/// change itself. It fails if the checksum doesn't fit.
private func readLine(_ range: Range<Int>, in bytes: UnsafeRawBufferPointer) throws -> (UInt64, Range<Int>) {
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
    guard checksum == crc32(UnsafeRawBufferPointer(rebasing: bytes[change])) else { throw reader.unreadable }
    return (number, change)
}
