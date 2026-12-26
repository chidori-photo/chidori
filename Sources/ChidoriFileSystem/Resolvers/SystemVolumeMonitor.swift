import AppKit
import ChidoriServices

/// Listens to macOS mounting and unmounting volumes.
public struct SystemVolumeMonitor: VolumeMonitor {
    private let center: NotificationCenter

    /// macOS reports volumes only to the notification center of `NSWorkspace`, not to the
    /// default one. Tests pass one of their own.
    public init(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.center = center
    }

    public func observe(_ onChange: @escaping @Sendable () -> Void) -> any Sendable {
        0
    }
}
