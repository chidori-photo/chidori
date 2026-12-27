/// Why a LightCraft library isn't read. Then nothing of it is used: half of the maintainer's
/// keywords, or keywords of another photo, would be worse than none.
public enum LibraryRefusal: Error, Equatable, Sendable {
    // The folder
    /// The folder has no `catalog.snap`.
    case notALibrary
    /// The library was never opened, or `catalog.lock` was removed. Making one would change the library.
    case noLockFile
    /// LightCraft or another program has it open.
    case isOpen
    /// A link, a folder or something else is in the place of a file.
    case notAFile(String)
    /// macOS refused to open, lock, list or clone something, with this error number.
    case failed(String, errno: Int32)
    /// There is something at the place for the copy already.
    case copyExists
    /// The copy would be a change to the library.
    case copyInsideLibrary
    /// LightCraft was stopped while it moved files, and this many notes about it are in the folder
    /// `moves`. Until it has opened the library again, with all disks connected, the paths of
    /// these photos can be those from before.
    case unfinishedMoves(Int)

    // The layout
    /// This isn't the JSON that LightCraft writes, from this byte on.
    case unreadable(file: String, byte: Int)
    /// It says that it is something else than a LightCraft catalog.
    case unknownFormat(file: String, String)
    /// Another build of LightCraft has written it.
    case unsupportedVersion(file: String, UInt32)
    case unknownKey(file: String, String)
    case repeatedKey(file: String, String)
    case missingKey(file: String, String)
    /// The snapshot lists segments, and has photos itself.
    case photosInBothPlaces

    // Segments
    /// The list has a wrong name, one name twice, or isn't in the order of the IDs.
    case invalidSegmentList(String)
    case damagedSegment(String, SegmentDamage)
    /// The snapshot says how many photos there are, and the segments have another number.
    case wrongPhotoCount(expected: UInt64, found: UInt64)

    // The log
    /// Counted from 1. The line was cut off, or something else in it is wrong.
    case unreadableLogLine(Int)
    /// There is at least one change that is neither in the snapshot nor before this line.
    case missingChange(beforeLine: Int)
    /// The change in this line can't be made: it is for a photo or album that isn't there, or adds
    /// one that is.
    case impossibleChange(line: Int)

    // What LightCraft would repair without a word
    /// It is stored under another ID than its own.
    case wrongID(LibraryRecord, UInt64)
    /// The IDs don't ascend, so one could be there twice.
    case unorderedID(LibraryRecord, UInt64)
    /// The next ID that LightCraft would give out is one that is used already.
    case usedNextID(LibraryRecord)
    /// The album with this ID is in one that doesn't exist, or that isn't a folder.
    case invalidParent(album: UInt64)
    /// The album with this ID is inside itself, directly or through others.
    case albumInsideItself(UInt64)

    // Values
    /// A flag, a label, or something in the rules of a smart album that this program doesn't know.
    case unknownValue(field: String, String)
}

public enum SegmentDamage: Equatable, Sendable {
    case missing, size, checksum, photoCount
    /// It has a photo that belongs into another segment.
    case idRange
}

public enum LibraryRecord: Equatable, Sendable {
    case photo, album, stack
}
