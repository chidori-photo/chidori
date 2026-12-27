import ChidoriDomain
import Foundation

/// A LightCraft library as the takeover needs it: read once from a clone, and never written to
/// (#470).
///
/// The photos aren't in here, because millions of them would fill the memory. `forEachPhoto`
/// reads them from the clone, one after another, as often as needed.
public struct LightCraftLibrary: Sendable {
    /// Every keyword, also those that only have others inside them and those without photos.
    /// Each one comes after the one that it is in.
    public let keywords: [LightCraftKeyword]
    /// The maintainer's own names for the color labels.
    public let labelNames: [Label: String]
    /// Collections, smart ones, and the folders for both, by ID.
    public let albums: [LightCraftAlbum]
    /// All records: also browsed photos, recently deleted ones and virtual copies.
    public let photoCount: Int
    /// Logs that LightCraft couldn't read once and set aside. Changes may be lost there.
    public let damagedLogs: [String]
    /// Not counted yet.
    public let changesInLog = 0
    public let keptCopies = 0

    private let snapshot: Snapshot
    private let keywordPositions: [[ExactText]: Int]

    /// Clones the library's files into a new folder, and reads the clone completely. If anything
    /// in it isn't as this program knows it, that throws a `LibraryRefusal`, and the clone is
    /// removed again.
    public init(cloning library: URL, to copy: URL) throws {
        let clone = try LibraryClone(of: library, to: copy)
        do {
            try self.init(clone)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    private init(_ clone: LibraryClone) throws {
        let snapshot = try Snapshot(clone)
        if clone.hasLog {
            try checkLog(MappedFile(clone.folder, LibraryFile.log), lastInSnapshot: snapshot.sequence)
        }
        self.snapshot = snapshot
        damagedLogs = clone.damagedLogs
        labelNames = try readLabelNames(snapshot)
        albums = try readAlbums(snapshot)
        try checkStacks(snapshot)

        var tree = KeywordTreeBuilder()
        try readKeywordList(snapshot, into: &tree)
        var count = 0
        var lastID: UInt64 = 0
        try snapshot.forEachPhoto { reader, id in
            let photo = try readPhoto(&reader, id: id, snapshot.format)
            tree.add(photo)
            count += 1
            lastID = id
        }
        try requireNextID(snapshot, "next_photo", .photo, after: lastID)
        photoCount = count
        keywords = tree.keywords
        keywordPositions = tree.positionsBySpelling
    }

    /// The place in `keywords` of one that a photo has. A photo can spell it in another case.
    func position(ofKeyword levels: [String]) -> Int? { keywordPositions[levels.map(ExactText.init)] }

    /// Reads all photos from the clone, by ascending ID.
    public func forEachPhoto(_ body: (LightCraftPhoto) throws -> Void) throws {
        try snapshot.forEachPhoto { reader, id in try body(readPhoto(&reader, id: id, snapshot.format)) }
    }
}
