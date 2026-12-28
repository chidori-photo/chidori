import CryptoKit
import Foundation

/// What `clean_names.py` lists on the NAS. It only has the folders that matter for the plan.
struct Listing {
    static let format = "clean names listing 1"

    enum Kind: String, Codable { case file, folder, other }

    struct Entry: Codable {
        let name: RealName
        let kind: Kind
        let size: Int64
        /// Nanoseconds.
        let time: Int64
        /// The file system's own number for the file, which stays when it gets another name.
        let inode: UInt64
        /// The quick fingerprint, only of files that could be mistaken for each other.
        let hash: String?

        /// As chidori stores times.
        var milliseconds: Int64 {
            let (whole, rest) = time.quotientAndRemainder(dividingBy: 1_000_000)
            return whole + (rest >= 500_000 ? 1 : rest < -500_000 ? -1 : 0)
        }
    }

    struct Wanted: Codable, Equatable {
        let folder: Bool
        let `in`: RealName
        let old: RealName
        let new: RealName
    }

    /// chidori's root folder, as the NAS calls it.
    let root: RealName
    /// By their paths below the root folder. Nil for one that isn't there.
    private(set) var folders: [RealName: [Entry]?] = [:]
    private(set) var wanted: [Wanted] = []

    private struct Line: Decodable {
        let `in`: RealName?
        let missing: Bool?
        let entries: [Entry]?
        let wanted: Wanted?
    }

    private struct Header: Decodable { let root: RealName }

    init(_ file: URL) throws {
        let (header, lines) = try LineFile.read(file, format: Self.format)
        root = try LineFile.decode(Header.self, header, file).root
        for line in lines {
            let line = try LineFile.decode(Line.self, line, file)
            if let wanted = line.wanted { self.wanted.append(wanted) }
            if let path = line.in { folders[path] = .some(line.entries) }
        }
    }

    func entries(in folder: RealName) -> [Entry]? { folders[folder] ?? nil }
}

/// What `clean_names.py` renames, with what it has to find there.
struct Rename: Codable, Equatable {
    static let format = "clean names renames 1"

    let n: Int
    let folder: Bool
    let `in`: RealName
    let old: RealName
    let new: RealName
    let size: Int64
    let time: Int64
    let inode: UInt64
}

/// What `clean_names.py` has done.
struct RenameLog {
    static let format = "clean names log 1"

    struct Header: Codable, Equatable {
        /// The number of the run that has made the list.
        let run: String
        /// The checksum of the list.
        let renames: String
    }

    let header: Header
    /// The numbers of those that have their new name now.
    let renamed: Set<Int>
    /// With the reasons.
    let refused: [Int: String]
    let changed: Set<Int>

    private struct Line: Decodable {
        let state: String
        let n: Int?
        let why: String?
        let changed: Bool?
    }

    init(_ file: URL) throws {
        guard let data = FileManager.default.contents(atPath: file.path), data.last == UInt8(ascii: "\n") else { throw NamesRefusal.logUnfinished }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        guard let first = lines.first, try LineFile.decode(LineFile.Header.self, first, file).format == Self.format else {
            throw NamesRefusal.wrongFile(file.lastPathComponent)
        }
        header = try LineFile.decode(Header.self, first, file)
        var states: [Int: Line] = [:], last = ""
        for line in lines.dropFirst() {
            let line = try LineFile.decode(Line.self, line, file)
            last = line.state
            if let n = line.n { states[n] = line }
        }
        guard ["all renamed", "all undone"].contains(last) else { throw NamesRefusal.logUnfinished }
        renamed = Set(states.filter { $0.value.state == "renamed" }.keys)
        refused = states.filter { $0.value.state == "refused" }.mapValues { $0.why ?? "" }
        changed = Set(states.filter { $0.value.changed == true }.keys)
    }
}

/// Files with one JSON value in each line. The first says what it is, and the last how many are between them.
enum LineFile {
    struct Header: Decodable { let format: String? }
    private struct End: Codable { let end: Int }

    static func read(_ file: URL, format: String) throws -> (header: Data, lines: ArraySlice<Data>) {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let lines = data.split(separator: UInt8(ascii: "\n"))
        guard let header = lines.first, (try? decode(Header.self, header, file))?.format == format else {
            throw NamesRefusal.wrongFile(file.lastPathComponent)
        }
        guard data.last == UInt8(ascii: "\n"), lines.count > 1, let last = lines.last,
              (try? JSONDecoder().decode(End.self, from: last))?.end == lines.count - 2 else {
            throw NamesRefusal.incompleteFile(file.lastPathComponent)
        }
        return (header, lines.dropFirst().dropLast())
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ line: Data, _ file: URL) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: line)
        } catch {
            throw NamesRefusal.wrongFile(file.lastPathComponent)
        }
    }

    static func write(_ header: some Encodable, _ lines: [some Encodable], to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(header) + Data("\n".utf8)
        for line in lines { data += try encoder.encode(line) + Data("\n".utf8) }
        try (data + encoder.encode(End(end: lines.count)) + Data("\n".utf8)).write(to: file, options: .atomic)
    }

    static func checksum(_ file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }
}
