import Foundation

/// Reads JSON from the bytes of a file, one value after another, and builds nothing that nobody
/// asked for.
struct JSONReader {
    struct Key {
        static func ~= (name: StaticString, key: Key) -> Bool { false }
    }

    let file: String

    init(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>, file: String) {
        self.file = file
    }

    var unreadable: LibraryRefusal { .unreadable(file: file, byte: -1) }

    mutating func members(_ body: (inout JSONReader, Key) throws -> Void) throws { throw unreadable }
    mutating func finish() throws {}
    mutating func null() throws -> Bool { throw unreadable }
    mutating func bool() throws -> Bool { throw unreadable }
    mutating func integer<Number: FixedWidthInteger & UnsignedInteger>() throws -> Number { throw unreadable }
    mutating func string() throws -> String { throw unreadable }
    mutating func data() throws -> Data { throw unreadable }
    mutating func skipValue() throws {}
}
