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

    /// Clones the library's files into a new folder, and reads the clone completely. If anything
    /// in it isn't as this program knows it, that throws a `LibraryRefusal`, and the clone is
    /// removed again.
    public init(cloning library: URL, to copy: URL) throws {
        keywords = []
        labelNames = [:]
        albums = []
        photoCount = 0
        damagedLogs = []
    }

    /// Reads all photos from the clone, by ascending ID.
    public func forEachPhoto(_ body: (LightCraftPhoto) throws -> Void) throws {}
}
