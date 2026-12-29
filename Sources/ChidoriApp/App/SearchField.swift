import AppKit
import SwiftUI

/// macOS's own field for searching, in a window that is only about what it finds. ⌘F goes there, which
/// SwiftUI's `TextField` can't do by itself, and Esc empties it.
struct SearchField: NSViewRepresentable {
    let prompt: String
    @Binding var text: String
    /// Whether it has the keyboard when the window opens.
    var takesKeyboard = false

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.takesKeyboard = takesKeyboard
        field.placeholderString = prompt
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(_ text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }

        /// AppKit names what a key means for a text. True means that it is done.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            control.stringValue = ""
            text.wrappedValue = ""
            return true
        }
    }

    private final class Field: NSSearchField {
        var takesKeyboard = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if takesKeyboard { window?.makeFirstResponder(self) }
        }

        /// macOS asks the window in front about a key with ⌘ before it asks the menus. There, ⌘F is for
        /// the photos.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers == "f",
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command else {
                return super.performKeyEquivalent(with: event)
            }
            return window?.makeFirstResponder(self) ?? false
        }
    }
}
