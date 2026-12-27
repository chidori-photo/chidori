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
