import ChidoriDomain

/// A file or folder on one mounting of a volume, at a path relative to its top.
public struct MountedPath: Equatable, Sendable {
    public let mount: VolumeMount
    public let path: RelativePath

    public init(mount: VolumeMount, path: RelativePath) {
        self.mount = mount
        self.path = path
    }
}

/// One rename on a volume. Both places have to be on the same mounting.
public struct FileRenameRequest: Equatable, Sendable {
    public let from: MountedPath
    public let to: MountedPath

    public init(from: MountedPath, to: MountedPath) {
        self.from = from
        self.to = to
    }
}

/// What went wrong. Whether the name changed all the same says `FileRenameOutcome`.
public enum FileRenameError: Error, Equatable, Sendable {
    /// The source or the folder that should hold the destination isn't there.
    case notFound
    /// Something is already at the destination.
    case alreadyExists
    /// A folder on the way isn't a folder, or it is a symbolic link.
    case notDirectory
    case permissionDenied
    /// The volume disconnected during the call.
    case unavailable
    /// The two places aren't on the same volume.
    case differentVolume
    /// The volume isn't mounted at the expected place anymore, or it was mounted again since.
    case differentMounting
    /// The file system can't rename without replacing, so nothing was tried.
    case notSupported
    case ioFailure(Int32)
}

/// How one rename ended, before or after a long stall.
public enum FileRenameOutcome: Equatable, Sendable {
    case renamed
    /// Nothing was renamed.
    case failed(FileRenameError)
    /// The call ended with an error that leaves open whether the name changed: the NAS can have
    /// renamed it just before the connection was lost. Only looking at both places tells.
    case unclear(FileRenameError)
}

/// Port that can only rename one file or folder, and never replaces or writes one.
///
/// A call can block for a long time on a stalled NAS. It runs on a thread of its own, and the
/// caller may stop waiting after its time limit. `completion` still runs exactly once when the
/// call has really ended, with how it ended, so that the caller can settle a journal entry that
/// is in doubt. It runs on a thread of its own, not the caller's thread.
public protocol FileMover: Sendable {
    /// Starts one rename and returns at once.
    ///
    /// - Parameter completion: Called exactly once when the call has ended, also when it was
    ///   refused before touching the disk, such as for another mounting. It runs on a thread of
    ///   its own, not the caller's thread.
    func rename(_ request: FileRenameRequest, whenEnded completion: @escaping @Sendable (FileRenameOutcome) -> Void)
}
