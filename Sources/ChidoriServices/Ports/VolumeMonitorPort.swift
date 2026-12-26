/// Port for what macOS reports about volumes.
///
/// A report is only a hint to look again (decision 0016). It says nothing about which
/// volume it is, because the same share can come back under another path, and it may not
/// come at all while the NAS merely stops answering.
public protocol VolumeMonitor: Sendable {
    /// Calls `onChange` whenever any volume was mounted or unmounted, for as long as
    /// something holds the object it returns. The call can come on any thread.
    func observe(_ onChange: @escaping @Sendable () -> Void) -> any Sendable
}
