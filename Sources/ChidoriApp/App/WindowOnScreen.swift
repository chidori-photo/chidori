import AppKit
import SwiftUI

/// Keeps the window on the screen when it opens.
///
/// A window opens where it was closed. If it was narrower than the smallest window is now,
/// macOS makes it wider to the right, and it could end outside of the screen.
struct WindowOnScreen: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowOnScreenView {
        WindowOnScreenView()
    }

    func updateNSView(_ view: WindowOnScreenView, context: Context) {}
}

/// An empty view, which only knows its window.
final class WindowOnScreenView: NSView {
    /// Ends by itself when it is released.
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // By then, the window has its former place and the width that its content needs.
        observation = window?.observe(\.isVisible) { [weak self] _, _ in
            // AppKit changes it on the main thread, which the compiler can't know.
            MainActor.assumeIsolated { self?.moveOntoScreen() }
        }
    }

    private func moveOntoScreen() {
        guard let window, window.isVisible, let screen = window.screen?.visibleFrame else {
            return
        }
        // Only when it opens. Later, it stays where the user puts it.
        observation = nil
        let start = max(screen.minX, min(window.frame.minX, screen.maxX - window.frame.width))
        if start != window.frame.minX {
            window.setFrameOrigin(NSPoint(x: start, y: window.frame.minY))
        }
    }
}
