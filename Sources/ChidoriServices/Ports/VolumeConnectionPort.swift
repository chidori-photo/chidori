import ChidoriDomain

/// One mounting of a volume, which ends when the volume is unmounted.
///
/// `sessionID` is the `f_fsid` from the mount table. macOS gives every mount a
/// new one, so a different value means that the volume was gone in between. It
/// is session data and never identifies the volume (decision 0013).
public struct VolumeMount: Equatable, Sendable {
    public let path: String
    public let sessionID: UInt64

    public init(path: String, sessionID: UInt64) {
        self.path = path
        self.sessionID = sessionID
    }
}

/// How an uncached read of a known file ended.
public enum UncachedReadResult: Equatable, Sendable {
    /// The NAS sent the first bytes.
    case succeeded
    /// The file isn't there or is empty now, so it can't show whether the NAS
    /// answers.
    case gone
    /// The read failed.
    case failed
}

/// Port for the two facts of the connection check (decision 0016): which mount
/// the volume has, and whether the NAS still answers.
///
/// Both calls can block on a stalled NAS, so call them through `NASReader`.
public protocol VolumeConnection: Sendable {
    /// The volume's current mount, or nil if it isn't mounted.
    func currentMount(of volume: Volume) -> VolumeMount?

    /// Reads the first bytes of a file from the NAS, bypassing the Mac's cache.
    func readFirstBytes(atPath path: String) -> UncachedReadResult
}
