import ChidoriDomain

/// A user-selected folder expressed as the volume that holds it and its path
/// relative to that volume's mount root.
public struct FolderLocation: Equatable, Sendable {
    public let volumeIdentity: VolumeIdentity
    public let relativePath: RelativePath

    public init(volumeIdentity: VolumeIdentity, relativePath: RelativePath) {
        self.volumeIdentity = volumeIdentity
        self.relativePath = relativePath
    }
}

/// Typed reasons a selected folder path cannot become a catalog root location.
public enum FolderLocationError: Error, Equatable, Sendable {
    /// The path is not an absolute filesystem path or cannot form a relative path.
    case invalidFolderPath
    /// The path is not inside any currently mounted volume.
    case volumeNotMounted
    /// The containing volume has no supported stable identity (SMB or local UUID).
    case unsupportedVolume
    /// The selected path is the volume root itself, not a folder inside it.
    case volumeRootSelected
}

/// Port that maps a user-selected absolute folder path to a stable volume
/// identity and root-relative display path.
///
/// Callers pass an absolute, symlink-resolved path such as the path from the
/// system folder picker; `.` and `..` components and NUL are rejected. Repeated
/// and trailing `/` separators are normalized, and the returned display path
/// preserves the selected path's scalar spelling.
public protocol FolderLocationResolver: Sendable {
    func location(forFolderAtPath path: String) throws -> FolderLocation
}
