import Foundation

/// One page of an SQLite file with nonsense written over it, as damage does. Open connections may
/// still know what was there, until another one changes something.
public struct OverwrittenPage {
    private let path: String
    private let offset: UInt64
    private let original: Data

    public init(_ page: UInt64, ofSize size: UInt64, inFileAtPath path: String) throws {
        self.path = path
        // Pages are counted from 1.
        offset = (page - 1) * size
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        original = try file.read(upToCount: Int(size)) ?? Data()
        try write(Data(repeating: 0xAB, count: Int(size)))
    }

    /// Puts back what was there, so that a test can read what else has changed meanwhile.
    public func repair() throws { try write(original) }

    private func write(_ data: Data) throws {
        let file = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? file.close() }
        try file.seek(toOffset: offset)
        try file.write(contentsOf: data)
    }
}
