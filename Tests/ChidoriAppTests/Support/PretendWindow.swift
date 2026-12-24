import AppKit

/// A window that is never shown can't be the one in front, so a test says whether it is.
final class PretendWindow: NSWindow {
    var isInFront = false {
        didSet {
            NotificationCenter.default.post(
                name: isInFront ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification,
                object: self
            )
        }
    }

    override var isKeyWindow: Bool { isInFront || super.isKeyWindow }
}
