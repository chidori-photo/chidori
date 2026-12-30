/// Classification of one filesystem entry, independent of platform APIs.
public enum FileEntryKind: String, Hashable, Sendable {
    case directory
    case regularFile
    case symlink
    case other
}

/// One immediate child returned by a directory listing.
///
/// `modifiedAt` is milliseconds since the Unix epoch and `fileSize` is bytes;
/// both are present for regular files when the platform reports them.
public struct FileEntry: Hashable, Sendable {
    public let name: String
    public let kind: FileEntryKind
    public let fileSize: Int64?
    public let modifiedAt: Int64?

    public init(
        name: String,
        kind: FileEntryKind,
        fileSize: Int64? = nil,
        modifiedAt: Int64? = nil
    ) {
        self.name = name
        self.kind = kind
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

/// Typed filesystem failures returned by `FileSystem` adapters.
public enum FileSystemError: Error, Equatable, Sendable {
    case notFound
    case notDirectory
    case permissionDenied
    /// The volume disconnected. Only errors that always mean this are reported
    /// as `unavailable`; the connection check judges all others.
    case unavailable
    /// The NAS didn't answer within the time limit of `NASReader`.
    case timedOut
    case ioFailure(Int32)
}

/// Read-only filesystem port for indexing. Adapters expose no path that
/// modifies an original (system invariant S1).
///
/// All calls can block on a stalled NAS, so make them through `NASReader`.
public protocol FileSystem: Sendable {
    /// Returns immediate children of the directory at absolute `path`, sorted by name.
    func listDirectory(atPath path: String) throws -> [FileEntry]

    /// Looks up one name and returns what is there, or nil if nothing is. A
    /// symlink isn't followed.
    ///
    /// During an outage, macOS can also say that a file isn't there. So nil only
    /// means that it is gone if the connection check passes before and after
    /// (decision 0016). Every other failure throws.
    func entryKind(atPath path: String) throws -> FileEntryKind?

    /// Looks up one name with its size and modification time, or nil if
    /// nothing is there. A symlink isn't followed. The default asks only for
    /// the kind, which is enough for callers that don't compare file details.
    func entry(atPath path: String) throws -> FileEntry?

    /// The same as `entry`, but asks the NAS by opening what is there. Nothing is read. The other looks can
    /// give an answer of the Mac that is up to about 30 seconds old (docs/benchmarks/folder-times.md). So use
    /// this one where the answer decides which photo a label, rating or keyword belongs to. It takes one or
    /// two round trips more, and if nothing is there, each folder from the volume's on is opened too.
    ///
    /// Throws if nobody can tell. That lasts as long as its cause, such as a file or a folder above it that may
    /// not be read, one that another program on this Mac has locked, or something on the NAS that is neither a
    /// file nor a folder. It also throws if opening it and looking it up say different things, which is over
    /// after about 30 seconds.
    ///
    /// The default is `entry`, for file systems that never give old answers.
    /// - Parameter mountPath: Where the volume is mounted that has `path`.
    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry?

    /// Returns the modification time of the folder itself, in milliseconds since the Unix epoch, or nil if
    /// it isn't known. A symlink isn't followed.
    ///
    /// It changes when something directly in the folder is created, deleted, renamed or moved, but not when
    /// a file in it is overwritten. Asking for it is much cheaper than a listing, also many times at once.
    /// Throws if no folder is there.
    func folderModificationTime(atPath path: String) throws -> Int64?
}

public extension FileSystem {
    func entry(atPath path: String) throws -> FileEntry? {
        guard let kind = try entryKind(atPath: path) else {
            return nil
        }
        return FileEntry(name: String(path.split(separator: "/").last ?? ""), kind: kind)
    }

    func openedEntry(atPath path: String, onVolumeAt mountPath: String) throws -> FileEntry? {
        try entry(atPath: path)
    }
}
