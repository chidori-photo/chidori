import Foundation
import Testing
@testable import LightCraftTakeover

/// The libraries in `Libraries/`, written by the maintainer's build of LightCraft. `make.sh` there
/// says how.
enum ExampleLibrary: String, CaseIterable {
    /// Right after a snapshot, when the log still has all that is in it.
    case snapshot
    /// With several segments, and one change of each kind that is only in the log.
    case log
    /// Hundreds of random changes, the last quarter only in the log. Some of them undo others.
    case random1 = "random-1", random2 = "random-2"
    /// From format 14, whose files LightCraft has kept beside it.
    case upgraded
    /// From the maintainer's build before, which gave another number to the same segments.
    case earlierBuild = "earlier-build"

    var base: URL {
        get throws {
            let resources = try #require(Bundle.module.resourceURL)
            return resources.appending(path: "Libraries/\(rawValue)", directoryHint: .isDirectory)
        }
    }
    var folder: URL { get throws { try base.appending(path: "library", directoryHint: .isDirectory) } }

    /// What LightCraft itself had after it opened the library.
    var expected: ExpectedLibrary {
        get throws {
            try JSONDecoder().decode(ExpectedLibrary.self, from: Data(contentsOf: base.appending(path: "expected.json")))
        }
    }
}

struct ExpectedLibrary: Decodable {
    struct Photo: Decodable {
        let id: UInt64
        let path: String?
        let fileSize: UInt64
        let width: UInt32
        let height: UInt32
        let captured: String?
        let keywords: [String]
        let rating: UInt8
        let label: String?
        let flag: String
        let deleted: Bool
        let browsed: Bool
        let copyOf: UInt64?
    }

    struct Album: Decodable {
        let id: UInt64
        let name: String
        let parent: UInt64?
        let folder: Bool
        let photos: [UInt64]
        let cover: UInt64?
        let order: UInt32?
    }

    let photos: [Photo]
    let albums: [Album]
    /// The tree without the keywords that only browsed or deleted photos have.
    let keywords: [[String]]
    let synonyms: Int
    let labelNames: [String: String]
    /// How many changes were only in the log.
    let replayed: Int
}

/// A copy of an example library in a temporary folder, which a test may damage.
final class TestLibrary {
    let base: URL
    var library: URL { base.appending(path: "library", directoryHint: .isDirectory) }
    var copy: URL { base.appending(path: "copy", directoryHint: .isDirectory) }

    init(_ example: ExampleLibrary) throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "chidori-lightcraft-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: example.folder, to: library)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func read() throws -> LightCraftLibrary {
        try LightCraftLibrary(cloning: library, to: copy)
    }

    func text(_ name: String) throws -> String {
        try String(contentsOf: library.appending(path: name), encoding: .utf8)
    }

    func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: library.appending(path: name))
    }

    /// Fails if the text isn't there exactly once, so that a test can't damage nothing.
    func replace(_ old: String, with new: String, in name: String = "catalog.snap") throws {
        let text = try text(name)
        try #require(text.components(separatedBy: old).count == 2, "\(old) isn't once in \(name)")
        try write(text.replacingOccurrences(of: old, with: new, options: .literal), to: name)
    }

    /// The only segment of the example `snapshot`. Afterwards the snapshot has its new size and checksum,
    /// as if LightCraft itself had written it like this.
    func replaceInSegment(_ old: String, with new: String) throws {
        let before = try segmentEntry()
        try replace(old, with: new, in: segmentName())
        try replace(before, with: segmentEntry())
    }

    /// Writes a file anew after a change to its JSON, with the members of all objects by name.
    func change(_ name: String, _ change: (NSMutableDictionary) throws -> Void) throws {
        let json = try JSONSerialization.jsonObject(with: Data(text(name).utf8), options: .mutableContainers)
        let root = try #require(json as? NSMutableDictionary)
        try change(root)
        try JSONSerialization.data(withJSONObject: root, options: .sortedKeys).write(to: library.appending(path: name))
    }

    /// The same for the only segment, as `replaceInSegment`.
    func changeSegment(_ body: (NSMutableDictionary) throws -> Void) throws {
        let before = try segmentEntry()
        try change(segmentName(), body)
        try replace(before, with: segmentEntry())
    }

    func segmentName() throws -> String {
        let names = try FileManager.default.contentsOfDirectory(atPath: library.appending(path: "segments").path)
        return try "segments/" + #require(names.first)
    }

    /// How the snapshot has the size and the checksum of the segment's file.
    func segmentEntry() throws -> String {
        let data = try Data(contentsOf: library.appending(path: segmentName()))
        return "\"bytes\":\(data.count),\"crc\":\(data.withUnsafeBytes(crc32))"
    }

    /// Writes a line of the log anew after a change to it, with the checksum that belongs to it.
    func changeLogLine(_ index: Int, _ change: (String) throws -> String) throws {
        var lines = try text("catalog.log").split(separator: "\n").map(String.init)
        let parts = try #require(try lines[index].wholeMatch(of: /\{"seq":([0-9]+),"crc":[0-9]+,"op":(.*)\}/))
        lines[index] = logLine(try #require(UInt64(parts.1)), try change(String(parts.2)))
        try write(lines.map { $0 + "\n" }.joined(), to: "catalog.log")
    }

    /// Adds changes to an empty log, after the 25 that the snapshot has.
    func writeLog(_ changes: [String]) throws {
        try write(zip(26..., changes).map { logLine($0, $1) + "\n" }.joined(), to: "catalog.log")
    }

    /// Everything that a change to the library would change: names, bytes, and the times of the
    /// last change of files and folders.
    func state() throws -> [String: [String]] {
        var state: [String: [String]] = [:]
        let names = try FileManager.default.subpathsOfDirectory(atPath: library.path)
        for name in names + [""] {
            var status = stat()
            let path = library.appending(path: name).path
            try #require(lstat(path, &status) == 0)
            let bytes = FileManager.default.contents(atPath: path)?.base64EncodedString() ?? "folder"
            state[name] = [
                bytes, "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)", "\(status.st_ino)",
                "\(status.st_ctimespec.tv_sec).\(status.st_ctimespec.tv_nsec)", "\(status.st_mode)", "\(status.st_nlink)",
            ]
        }
        return state
    }
}

extension LightCraftLibrary {
    var photos: [LightCraftPhoto] {
        get throws {
            var photos: [LightCraftPhoto] = []
            try forEachPhoto { photos.append($0) }
            return photos
        }
    }
}

func logLine(_ number: UInt64, _ change: String) -> String {
    "{\"seq\":\(number),\"crc\":\(Data(change.utf8).withUnsafeBytes(crc32)),\"op\":\(change)}"
}

/// The object at a place in JSON, where the elements of an array count from 0.
func member(_ path: [String], of root: NSMutableDictionary) throws -> NSMutableDictionary {
    let found = try path.reduce(root as Any) { object, name in
        if let array = object as? NSMutableArray { return array[try #require(Int(name))] }
        return try #require((object as? NSMutableDictionary)?[name], "\(path)")
    }
    return try #require(found as? NSMutableDictionary, "\(path)")
}

/// Text as scalars, because Swift's `==` doesn't tell two ways of storing an accent apart.
func scalars(_ path: [String]) -> [[Unicode.Scalar]] {
    path.map { Array($0.unicodeScalars) }
}
