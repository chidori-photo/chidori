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
        Observer(center, onChange)
    }

    /// Calls a function for each notification. The center holds such an object only
    /// weakly, so it stops by itself once nothing else holds it.
    ///
    /// The center calls it by the name of its method, which works only for a method that
    /// Objective-C can see (`@objc`) in a subclass of `NSObject`.
    private final class Observer: NSObject, Sendable {
        private let onChange: @Sendable () -> Void

        init(_ center: NotificationCenter, _ onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
            super.init()
            // Not `willUnmount`, which didn't come when the NAS stopped answering.
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
                center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
            }
        }

        @objc private func volumesChanged() {
            onChange()
        }
    }
}
