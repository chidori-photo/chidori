import AppKit
import SwiftUI

/// Keeps a window on the screen that macOS makes wider when it opens.
///
/// A window opens where it was closed. If it was narrower than the smallest window is now,
/// macOS makes it wider to the right, and it could end outside of the screen. It then has
/// exactly the smallest width. A wider one is where the user left it, so it stays there.
///
/// One that was closed with the smallest width looks the same and moves too: macOS doesn't
/// say how wide a window was when it closed.
struct WindowOnScreen: NSViewRepresentable {
    let smallestWidth: CGFloat

    func makeNSView(context: Context) -> WindowOnScreenView {
        WindowOnScreenView(smallestWidth: smallestWidth)
    }

    func updateNSView(_ view: WindowOnScreenView, context: Context) {}
}

/// An empty view, which only knows its window.
final class WindowOnScreenView: NSView {
    private let smallestWidth: CGFloat
    /// Ends by itself when it is released.
    private var observation: NSKeyValueObservation?

    init(smallestWidth: CGFloat) {
        self.smallestWidth = smallestWidth
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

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
        guard window.frame.width <= smallestWidth else { return }
        let start = max(screen.minX, min(window.frame.minX, screen.maxX - window.frame.width))
        if start != window.frame.minX {
            window.setFrameOrigin(NSPoint(x: start, y: window.frame.minY))
        }
    }
}
