import Foundation
import zlib

/// A file that macOS reads into memory piece by piece, as its bytes are used.
///
/// If a mapped file gets shorter or its disk goes away, the program ends with a signal. So this
/// is only for the clone in the run's folder, which nothing else changes.
struct MappedFile {
    let name: String
    let data: Data

    init(_ folder: URL, _ name: String) throws {
        self.name = name
        do {
            data = try Data(contentsOf: folder.appending(path: name), options: .alwaysMapped)
        } catch {
            throw LibraryRefusal.failed(name, errno: ((error as NSError).underlyingErrors.first as? POSIXError)?.code.rawValue ?? EIO)
        }
    }

    /// Hands out a reader for a part of the file. It is only valid inside `body`.
    func read<Result>(_ range: Range<Int>? = nil, _ body: (inout JSONReader) throws -> Result) throws -> Result {
        try data.withUnsafeBytes { bytes in
            var reader = JSONReader(bytes, in: range ?? 0..<bytes.count, file: name)
            return try body(&reader)
        }
    }

    /// The same for a member whose place was found before.
    func read<Result>(
        _ key: String, of places: [String: Range<Int>], _ body: (inout JSONReader) throws -> Result
    ) throws -> Result {
        guard let place = places[key] else { throw LibraryRefusal.missingKey(file: name, key) }
        return try read(place, body)
    }

    /// The members of an object by their names, as they are in the file, each with the place of its
    /// value. An escaped name stays escaped, and so isn't known to `MemberNames`.
    func places(in reader: inout JSONReader) throws -> [String: Range<Int>] {
        var places: [String: Range<Int>] = [:]
        try reader.members { reader, key in
            let name = key.source
            guard places.updateValue(try reader.range(), forKey: name) == nil else {
                throw LibraryRefusal.repeatedKey(file: self.name, name)
            }
        }
        return places
    }
}

/// The checksum that LightCraft stores for each segment and each line of its log.
func crc32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    UInt32(crc32_z(0, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count))
}
