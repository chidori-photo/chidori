import Foundation
import ChidoriDomain

/// A picture that was read from the NAS, and the file that it is of.
public struct ReadPicture: Sendable {
    /// The JPEG of a thumbnail, or all that a photo file has.
    public let data: Data
    /// What the open file said about itself, or nil if that isn't known: ffmpeg opens a video itself, and
    /// someone can write to a photo while it is read.
    ///
    /// It has no default value, so that no adapter forgets to say it.
    public let file: PictureSource.SeenFile?

    public init(data: Data, file: PictureSource.SeenFile?) {
        self.data = data
        self.file = file
    }
}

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
    /// for each. For the same reason, nobody notices the picture of another video if the known one was put back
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

    /// Reads a picture and says which file it is of.
    ///
    /// The file that was open for it says that best: nobody else has to be asked, and the Mac never gives an
    /// old answer about an open file. Only for a picture that doesn't come with its file, `lookUp` finds out
    /// what is there right afterwards, so that one replaced meanwhile is noticed too. If another file is there
    /// then, it can have come before or after the picture was read. So the picture is read once more, and only
    /// the second one counts: it was read between two looks that found the same file. That takes twice as
    /// long, but only for a video that was replaced, or a photo that someone writes to.
    ///
    /// - Parameters:
    ///   - known: The size and time that the catalog has.
    ///   - lookUp: `of`, for the file that `read` reads.
    static func reading(
        _ known: SeenFile, _ read: () throws -> ReadPicture, lookUp: () -> PictureSource
    ) rethrows -> (picture: Data, source: PictureSource) {
        let picture = try read()
        if let file = picture.file {
            return (picture.data, of(file, known: known))
        }
        let source = lookUp()
        guard case .anotherFile(_?) = source else {
            return (picture.data, source)
        }
        let again = try read()
        if let file = again.file {
            return (again.data, of(file, known: known))
        }
        return (again.data, lookUp() == source ? source : .unclear)
    }

    private static func of(_ file: SeenFile, known: SeenFile) -> PictureSource {
        file.size == known.size && KnownFile.isSameTime(file.modifiedAt, known.modifiedAt)
            ? .knownFile : .anotherFile(file)
    }

    /// Opens the file to find out which one is there. Only looking it up could give the size and time of an
    /// earlier one (`FileSystem.openedEntry`). It takes two or three round trips to the NAS and blocks its
    /// thread.
    ///
    /// - Parameters:
    ///   - mountPath: Where the volume is mounted that has `path`.
    ///   - known: The size and time that the catalog has.
    ///   - fileSystem: Without it, as in previews, nothing is compared.
    static func of(
        _ path: String, onVolumeAt mountPath: String, known: SeenFile, in fileSystem: (any FileSystem)?
    ) throws -> PictureSource {
        guard let fileSystem else {
            return .knownFile
        }
        guard let file = try fileSystem.openedEntry(atPath: path, onVolumeAt: mountPath) else {
            return .anotherFile(nil)
        }
        // Without both, a check of the folder wouldn't take it for another file either (decision 0017).
        guard let size = file.fileSize, let time = file.modifiedAt else {
            return .unclear
        }
        return of(SeenFile(size: size, modifiedAt: time), known: known)
    }
}
