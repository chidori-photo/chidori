import Foundation

/// Reads JSON from the bytes of a file, one value after another, and builds nothing that nobody
/// asked for.
///
/// `JSONDecoder` needs the whole document in memory, and a library's file can have gigabytes.
/// This one goes over the bytes of a memory-mapped file, which macOS reads as they are needed and
/// drops again when memory is short.
///
/// It is a value with a position: whoever copies it can read the same place twice. Release builds
/// don't check the bounds of an `UnsafeRawBufferPointer`, so every access here does.
struct JSONReader {
    /// The name of a member of an object, still as bytes, so that comparing it needs no `String`.
    struct Key {
        fileprivate let bytes: UnsafeRawBufferPointer
        fileprivate let raw: JSONReader

        /// Lets `switch key { case "id": … }` compare the bytes. LightCraft never escapes the
        /// names that this reader knows, so an escaped one isn't equal.
        static func ~= (name: StaticString, key: Key) -> Bool {
            name.utf8CodeUnitCount == key.bytes.count
                && key.bytes.elementsEqual(UnsafeRawBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount))
        }

        func text() throws -> String {
            var reader = raw
            return try reader.string()
        }

        /// As it is in the file, for a refusal.
        var source: String { String(decoding: bytes, as: UTF8.self) }

        func id() throws -> UInt64 {
            var reader = JSONReader(bytes, in: 0..<bytes.count, file: raw.file)
            guard let id: UInt64 = try? reader.integer(), (try? reader.finish()) != nil else { throw raw.unreadable }
            return id
        }
    }

    /// As in the library that LightCraft reads with, which refuses to go deeper too.
    private static let maxDepth = 127

    let file: String
    private let bytes: UnsafeRawBufferPointer
    private(set) var position: Int
    private let end: Int

    /// `range` has to be inside `bytes`, and `bytes` has to outlive the reader.
    init(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>, file: String) {
        precondition(range.lowerBound >= 0 && range.upperBound <= bytes.count)
        self.bytes = bytes
        self.file = file
        position = range.lowerBound
        end = range.upperBound
    }

    var unreadable: LibraryRefusal { .unreadable(file: file, byte: position) }

    // MARK: - Objects and arrays

    /// Calls `body` for each member of an object, in the order of the file. It has to read the
    /// member's value, or skip it.
    mutating func members(_ body: (inout JSONReader, Key) throws -> Void) throws {
        try expect("{")
        if try take("}") { return }
        repeat {
            skipSpace()
            let start = position
            try skipString()
            // Without the quotation marks.
            let name = UnsafeRawBufferPointer(rebasing: bytes[start + 1..<position - 1])
            let raw = JSONReader(bytes, in: start..<position, file: file)
            try expect(":")
            try body(&self, Key(bytes: name, raw: raw))
        } while try take(",")
        try expect("}")
    }

    /// Calls `body` for each member of an object whose names are known, and refuses it if a name is
    /// unknown, repeated or missing. So `body` can leave out names that nobody needs, and sets
    /// everything that it reads from the required ones.
    mutating func members(_ names: MemberNames, _ body: (inout JSONReader, Key) throws -> Void) throws {
        var found = MemberNames.Found()
        try members { reader, key in
            try found.add(key, of: names, file: reader.file)
            try body(&reader, key)
        }
        try found.finish(names, file: file)
    }

    /// Calls `body` for each element of an array, which it has to read or skip.
    mutating func elements(_ body: (inout JSONReader) throws -> Void) throws {
        try expect("[")
        if try take("]") { return }
        repeat { try body(&self) } while try take(",")
        try expect("]")
    }

    /// Fails if anything but spaces follows.
    mutating func finish() throws {
        skipSpace()
        guard position == end else { throw unreadable }
    }

    // MARK: - Values

    /// Reads `null`, or leaves everything as it is.
    mutating func null() throws -> Bool {
        skipSpace()
        guard peek == UInt8(ascii: "n") else { return false }
        try word("null")
        return true
    }

    mutating func bool() throws -> Bool {
        skipSpace()
        if peek == UInt8(ascii: "t") {
            try word("true")
            return true
        }
        try word("false")
        return false
    }

    mutating func integer<Number: FixedWidthInteger & UnsignedInteger>() throws -> Number {
        skipSpace()
        let start = position
        var number: Number = 0
        while let byte = peek, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
            let (tenfold, overflow) = number.multipliedReportingOverflow(by: 10)
            let (sum, carry) = tenfold.addingReportingOverflow(Number(byte - UInt8(ascii: "0")))
            guard !overflow, !carry else { throw unreadable }
            number = sum
            position += 1
        }
        // Not only the start of `1.5` or `1e3`, nor `01`, which isn't a number in JSON.
        guard position > start, peek.map(isPlain) != true,
              position == start + 1 || bytes[start] != UInt8(ascii: "0") else { throw unreadable }
        return number
    }

    mutating func string() throws -> String {
        skipSpace()
        let start = position
        let isEscaped = try skipString()
        let text: String? = if isEscaped {
            // Rare, so it can be slow.
            try? JSONDecoder().decode(String.self, from: Data(bytes[start..<position]))
        } else {
            String(validating: bytes[start + 1..<position - 1], as: UTF8.self)
        }
        guard let text else { throw LibraryRefusal.unreadable(file: file, byte: start) }
        return text
    }

    /// A value as it is in the file.
    mutating func range() throws -> Range<Int> {
        skipSpace()
        let start = position
        try skipValue()
        return start..<position
    }

    /// The JSON text of a value, which somebody else will read. So its words, numbers and escapes
    /// have to make sense too.
    mutating func data() throws -> Data {
        let place = try range()
        let data = Data(bytes[place])
        guard (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil else {
            throw LibraryRefusal.unreadable(file: file, byte: place.lowerBound)
        }
        return data
    }

    /// Goes past a value. Its brackets, strings, commas and colons have to fit together, but it
    /// doesn't look whether its words and numbers make sense: nobody reads them.
    mutating func skipValue() throws {
        // One bit for each open bracket, set for an object. No array, so nothing is allocated.
        var open: UInt128 = 0
        var depth = 0
        while true {
            skipSpace()
            if peek == UInt8(ascii: "\"") {
                try skipString()
            } else if peek == UInt8(ascii: "{") || peek == UInt8(ascii: "[") {
                guard depth < Self.maxDepth else { throw unreadable }
                let isObject = peek == UInt8(ascii: "{")
                position += 1
                if try !take(isObject ? "}" : "]") {
                    open = open << 1 | (isObject ? 1 : 0)
                    depth += 1
                    if isObject { try skipName() }
                    continue
                }
            } else {
                try skipPlain()
            }
            // A value ended here, and maybe the ones that it is in.
            while depth > 0, try !take(",") {
                try expect(open & 1 == 1 ? "}" : "]")
                open >>= 1
                depth -= 1
            }
            if depth == 0 { return }
            if open & 1 == 1 { try skipName() }
        }
    }

    private mutating func skipName() throws {
        skipSpace()
        try skipString()
        try expect(":")
    }

    // MARK: - Bytes

    private var peek: UInt8? { position < end ? bytes[position] : nil }

    private func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\t")
    }

    private mutating func skipSpace() {
        while let byte = peek, isSpace(byte) { position += 1 }
    }

    private mutating func take(_ character: Unicode.Scalar) throws -> Bool {
        skipSpace()
        guard peek == UInt8(ascii: character) else { return false }
        position += 1
        return true
    }

    private mutating func expect(_ character: Unicode.Scalar) throws {
        guard try take(character) else { throw unreadable }
    }

    private mutating func word(_ word: StaticString) throws {
        let start = position
        try skipPlain()
        guard bytes[start..<position].elementsEqual(UnsafeRawBufferPointer(start: word.utf8Start, count: word.utf8CodeUnitCount))
        else { throw LibraryRefusal.unreadable(file: file, byte: start) }
    }

    /// Goes past a number, `true`, `false` or `null`.
    private mutating func skipPlain() throws {
        let start = position
        while let byte = peek, isPlain(byte) { position += 1 }
        guard position > start else { throw unreadable }
    }

    private func isPlain(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "E"): true
        default: false
        }
    }

    /// Goes past a string, and says whether it has a backslash.
    @discardableResult
    private mutating func skipString() throws -> Bool {
        guard peek == UInt8(ascii: "\"") else { throw unreadable }
        position += 1
        var isEscaped = false
        while true {
            skipText()
            if peek == UInt8(ascii: "\"") { break }
            guard peek == UInt8(ascii: "\\") else { throw unreadable }
            isEscaped = true
            position += 1
            // Whatever is escaped belongs to the text, also a quotation mark.
            guard let byte = peek, byte >= 0x20 else { throw unreadable }
            position += 1
        }
        position += 1
        return isEscaped
    }

    /// Goes to the next quotation mark, backslash or control character. JSON has those only
    /// escaped.
    ///
    /// Eight bytes at a time, because the edits of a photo can have strings of a megabyte. If a
    /// byte is below 32, subtracting 32 from it borrows, which sets its highest bit. A byte that
    /// is searched for becomes 0 with `^`, and then subtracting 1 does the same. Only bytes
    /// after a hit can be wrong, because of the borrowing, so the first one counts.
    private mutating func skipText() {
        let ones: UInt64 = 0x0101_0101_0101_0101
        while end - position >= 8 {
            let text = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt64.self))
            let quote = text ^ (ones &* 0x22)
            let backslash = text ^ (ones &* 0x5C)
            let control = (text &- (ones &* 0x20)) & ~text
            let hits = (control | (quote &- ones) & ~quote | (backslash &- ones) & ~backslash) & (ones &* 0x80)
            if hits != 0 {
                position += hits.trailingZeroBitCount / 8
                return
            }
            position += 8
        }
        while let byte = peek, byte >= 0x20, byte != UInt8(ascii: "\""), byte != UInt8(ascii: "\\") { position += 1 }
    }
}
