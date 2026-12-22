import AppKit
import SwiftUI

/// A view in a window that is never shown. Keyboard shortcuts work there too, so a
/// test can check which button a key belongs to.
@MainActor
final class OffscreenWindow {
    enum Key: UInt16 {
        case returnKey = 36
        case escape = 53

        var characters: String { self == .escape ? "\u{1b}" : "\r" }
    }

    private let window: NSWindow

    init(_ view: some View, width: CGFloat = 1_000, height: CGFloat = 800) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
    }

    /// Presses a key as the window handles it, and returns whether a button took it.
    func press(_ key: Key) -> Bool {
        window.layoutIfNeeded()
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.rawValue)
        else { return false }
        return window.performKeyEquivalent(with: event)
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}
