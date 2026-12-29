import ChidoriDomain

/// Whether a picture shows the photo that the catalog has in that place.
///
/// Another file can take a photo's name on the NAS, and until the next check of the folder only
/// the picture shows it. The name, the label and everything else are still those of the earlier
/// photo. So whoever shows a picture has to know this before the user changes something
/// (system invariant S9, issue #642).
public enum PictureSource: Equatable, Sendable {
    /// The file has the size and time that the catalog knows. Pictures from the cache count as this
    /// too: only those of such files get there. Nobody knows that of thumbnails that a version before
    /// `is_checked` made (decision 0012), but they aren't looked up, because that would take one lookup
    /// for each. For the same reason, nobody notices a picture of another file if the known one was put back
    /// in the moment between reading and looking up.
    case knownFile
    /// The picture is of another file, which is there with this size and time. Nil if none is there anymore:
    /// then nobody knows which one the picture is of.
    case anotherFile(SeenFile?)
    /// The NAS didn't say.
    case unclear

    /// The size and the modification time of a file whose picture was read.
    public struct SeenFile: Hashable, Sendable {
        public let size: Int64
        /// Milliseconds since the Unix epoch.
        public let modifiedAt: Int64

        public init(size: Int64, modifiedAt: Int64) {
            self.size = size
            self.modifiedAt = modifiedAt
        }

        /// Whether the item is there and stands for this file.
        ///
        /// - Parameter place: The item in whose place the file was seen.
        public func isFile(of item: MediaItem, inPlaceOf place: MediaItem) -> Bool {
            !item.isMissing && item.isInSamePlace(as: place)
                && KnownFile(item).isSameFile(size: size, modifiedAt: modifiedAt)
        }
    }

    /// Reads a picture and says which file it is of. It looks the file up right after reading it, so that
    /// one replaced meanwhile is noticed too.
    ///
    /// If another file is there, it can have come before or after the picture was read. So the picture is
    /// read once more, and only the second one counts: it was read between two lookups that found the same
    /// file. That takes twice as long, but only for a photo that was replaced.
    ///
    /// - Parameter lookUp: `of`, for the file that `read` reads.
    static func reading<Picture>(
        _ read: () throws -> Picture, lookUp: () -> PictureSource
    ) rethrows -> (picture: Picture, source: PictureSource) {
        let picture = try read()
        let source = lookUp()
        guard case .anotherFile(_?) = source else {
            return (picture, source)
        }
        let again = try read()
        return (again, lookUp() == source ? source : .unclear)
    }

    /// Looks the file up. It costs one lookup on the NAS and blocks its thread.
    ///
    /// - Parameter fileSystem: Without it, as in previews, nothing is compared.
    static func of(
        _ path: String, fileSize: Int64, modifiedAt: Int64, in fileSystem: (any FileSystem)?
    ) throws -> PictureSource {
        guard let fileSystem else {
            return .knownFile
        }
        guard let file = try fileSystem.entry(atPath: path) else {
            return .anotherFile(nil)
        }
        // Without both, a check of the folder wouldn't take it for another file either (decision 0017).
        guard let size = file.fileSize, let time = file.modifiedAt else {
            return .unclear
        }
        return size == fileSize && KnownFile.isSameTime(time, modifiedAt)
            ? .knownFile : .anotherFile(SeenFile(size: size, modifiedAt: time))
    }
}
