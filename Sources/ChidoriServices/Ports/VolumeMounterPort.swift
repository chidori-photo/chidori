import ChidoriDomain

/// Why macOS didn't connect a share, as far as it tells.
public enum VolumeMountFailure: Equatable, Sendable {
    /// The server didn't answer in time.
    case noAnswer
    /// The server can't be found, or the network doesn't lead to it.
    case serverNotReached
    /// The user name or password wasn't accepted.
    case notAllowed
    case shareNotFound
    /// Any other error number of macOS.
    case other(Int32)
}

/// How a request to connect a share ended.
public enum VolumeMountOutcome: Equatable, Sendable {
    /// macOS says that the share is mounted, now or already before. Whether it is the
    /// library's volume, only `VolumeMountResolver` says.
    case mounted
    /// The user canceled macOS's dialog, or the task was canceled.
    case canceled
    case failed(VolumeMountFailure)
}

/// Port for asking macOS to connect the share of a network volume.
///
/// macOS asks for the password and keeps it. chidori never sees one.
public protocol VolumeMounter: Sendable {
    /// Returns once macOS has answered, after a time limit, or when the task is canceled.
    /// A local volume can't be connected.
    func mount(_ volume: VolumeIdentity) async -> VolumeMountOutcome
}
