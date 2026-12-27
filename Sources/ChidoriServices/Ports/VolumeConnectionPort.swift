import ChidoriDomain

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
