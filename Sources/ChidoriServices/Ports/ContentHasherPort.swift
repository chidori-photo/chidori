import ChidoriDomain

/// Typed failures computing a file's quick content fingerprint.
public enum ContentHashingError: Error, Equatable, Sendable {
    case notFound
    case permissionDenied
    /// The volume disconnected, as for `FileSystemError.unavailable`.
    case unavailable
    case notRegularFile
    case ioFailure(Int32)
}

/// Port for computing the lazy quick content fingerprint of a regular file.
///
/// Implementations must not follow symlinks, must read at most three 64 KiB
/// samples (or the whole file when smaller). The fingerprint is used only for
/// rename/move matching. Reads can block on a stalled NAS, so call them through
/// `NASReader`.
public protocol ContentHasher: Sendable {
    func quickFingerprint(atPath path: String) throws -> ContentFingerprint
}
