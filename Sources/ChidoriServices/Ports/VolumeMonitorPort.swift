/// What macOS can report that concerns volumes.
public enum VolumeReport: Equatable, Sendable {
    /// Some volume was mounted or unmounted.
    case volumesChanged
    /// The Mac woke from sleep.
    case woke
}

/// Port for what macOS reports about volumes.
///
/// A report is only a hint to look again (decision 0016). It says nothing about which
/// volume it is, because the same share can come back under another path, and it may not
/// come at all while the NAS merely stops answering.
public protocol VolumeMonitor: Sendable {
    /// Calls `onReport` with every report, for as long as something holds the object it
    /// returns. The call can come on any thread.
    func observe(_ onReport: @escaping @Sendable (VolumeReport) -> Void) -> any Sendable
}
