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
    /// By path.
    public let labeledFolders: [LightCraftFolder]
    /// All records: also browsed photos, recently deleted ones and virtual copies.
    public let photoCount: Int
    /// How many changes were only in the log.
    public let changesInLog: Int
    /// Logs that LightCraft couldn't read once and set aside. Changes may be lost there.
    public let damagedLogs: [String]
    /// Files from before an upgrade, such as `catalog.snap.v14-7`. Nothing in them is read.
    public let keptCopies: Int

    private let snapshot: Snapshot
    private let loggedPhotos: LoggedPhotos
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
        var state = try CatalogState(snapshot)
        var changes = 0
        if clone.hasLog {
            try readLog(MappedFile(clone.folder, LibraryFile.log), after: snapshot.sequence) { change, line in
                try state.apply(change, line: line)
                changes += 1
            }
        }
        self.snapshot = snapshot
        loggedPhotos = state.photos
        changesInLog = changes
        damagedLogs = clone.damagedLogs
        keptCopies = clone.keptCopies
        labelNames = state.labelNames
        labeledFolders = state.folderLabels.map { LightCraftFolder(path: $0.key.text, label: $0.value) }
            .sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        albums = state.albums.values.sorted { $0.id < $1.id }

        var tree = KeywordTreeBuilder()
        // In the order of LightCraft, which decides how a level is spelled.
        for (_, keyword) in state.listedKeywords.sorted(by: { $0.key.text.utf8.lexicographicallyPrecedes($1.key.text.utf8) }) {
            tree.add(keyword)
        }
        var count = 0
        try loggedPhotos.forEach(in: snapshot) { photo in
            tree.add(photo)
            count += 1
        }
        photoCount = count
        keywords = tree.keywords
        keywordPositions = tree.positionsBySpelling
    }

    /// The place in `keywords` of one that a photo has. A photo can spell it in another case.
    func position(ofKeyword levels: [String]) -> Int? { keywordPositions[levels.map(ExactText.init)] }

    /// Reads all photos from the clone, by ascending ID, with the changes that the log has.
    public func forEachPhoto(_ body: (LightCraftPhoto) throws -> Void) throws {
        try loggedPhotos.forEach(in: snapshot, body)
    }
}
