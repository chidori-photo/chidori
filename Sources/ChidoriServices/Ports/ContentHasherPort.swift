import ChidoriDomain

/// Typed failures computing a file's quick content fingerprint.
public enum ContentHashingError: Error, Equatable, Sendable {
    case notFound
    case permissionDenied
    /// The volume disconnected, as for `FileSystemError.unavailable`.
    case unavailable
    case notRegularFile
    /// The file isn't the expected one, or it changed while it was read.
    case fileChanged
    case ioFailure(Int32)
}

/// Port for computing the lazy quick content fingerprint of a regular file.
///
/// Implementations must not follow symlinks, must read at most three 64 KiB
/// samples (or the whole file when smaller). The fingerprint is used only for
/// rename/move matching. Reads can block on a stalled NAS, so call them through
/// `NASReader`.
///
/// The caller says which file it means, by the size and modification time that
/// it saw. Another file may have taken the name since, and its fingerprint would
/// send a label to the wrong photo. So the open file must have that size and
/// time (`KnownFile.isSameFile`), and they must not change at all while it is
/// read, not even by less than a second. Otherwise implementations throw
/// `ContentHashingError.fileChanged`.
public protocol ContentHasher: Sendable {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint
}
