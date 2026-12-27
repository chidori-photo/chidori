import AppKit

/// A click that waits until no second one can follow, because what it does moves the photos. The
/// second click of a double-click would be on another one.
///
/// Whatever else the user does meanwhile counts instead. This is the only place that notices it:
/// keys and mouse buttons as they come, and at the end whether everything is still as it was.
@MainActor
final class WaitingClick: NSObject {
    private static let otherInput: NSEvent.EventTypeMask = [
        .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]

    /// Ends once the click has done its work, or something else came first.
    private(set) var waiting: Task<Void, Never>?
    /// Returns when no second click can follow. A variable, so that a test can decide when that is.
    var secondClickTime: @MainActor () async -> Void = {
        try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
    }
    private var monitor: Any?

    /// - Parameters:
    ///   - isStillThere: Whether the window shows the same as when the user clicked. That can change
    ///     without a key or a click, such as with VoiceOver.
    ///   - action: What the click does.
    func wait(while isStillThere: @escaping () -> Bool, then action: @escaping () -> Void) {
        cancel()
        monitor = NSEvent.addLocalMonitorForEvents(matching: Self.otherInput) { [weak self] event in
            self?.cancel()
            // Handed on, so nothing is lost.
            return event
        }
        // A menu gets its clicks and keys from macOS, past the monitor.
        NotificationCenter.default.addObserver(
            self, selector: #selector(cancel), name: NSMenu.didBeginTrackingNotification, object: nil)
        waiting = Task {
            await secondClickTime()
            guard !Task.isCancelled else {
                return
            }
            stopWatching()
            if isStillThere(), !isInputWaiting {
                action()
            }
        }
    }

    @objc private func cancel() {
        waiting?.cancel()
        stopWatching()
    }

    private func stopWatching() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        NotificationCenter.default.removeObserver(self)
    }

    /// Whether a key or a click has come that the app hasn't handled yet, because the main thread
    /// was busy. It stays where it is.
    private var isInputWaiting: Bool {
        NSApplication.shared.nextEvent(
            matching: Self.otherInput, until: nil, inMode: .default, dequeue: false) != nil
    }
}
