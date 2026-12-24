import AppKit
import SwiftUI

/// Gives the keyboard to the field for adding keywords. The panel can still be hidden
/// then, so the field takes it as soon as it is in the window.
@MainActor
final class KeywordFieldFocus {
    weak var field: NSTextField?
    private var isWaiting = false

    func takeKeyboard() {
        guard let field, let window = field.window else {
            isWaiting = true
            return
        }
        isWaiting = false
        // Not again while it is edited, because that would select the text.
        if field.currentEditor() == nil {
            window.makeFirstResponder(field)
        }
    }

    /// Shows the text at once. SwiftUI does it a moment later, and a letter typed before
    /// that would be added to the text from before.
    func show(_ text: String) {
        if let field, field.stringValue != text {
            field.stringValue = text
        }
    }

    /// Selects the text while it is edited, so that the next letter replaces it.
    func selectText() {
        field?.currentEditor()?.selectAll(nil)
    }

    func fieldDidMoveToWindow() {
        if isWaiting {
            takeKeyboard()
        }
    }
}

/// A text field whose arrow keys, Return and Escape belong to a list of options below
/// it. The keyboard stays in the field all the time.
///
/// AppKit's field instead of SwiftUI's, because it hands on these keys by name. An input
/// method, which needs them to choose characters, gets them first.
struct KeywordTextField: NSViewRepresentable {
    let text: String
    let label: String
    let help: String
    let focus: KeywordFieldFocus
    let onChange: (String) -> Void
    /// Whether there was something to move in. Otherwise the key moves in the text.
    let onMove: (_ forward: Bool) -> Bool
    let onReturn: () -> Void
    /// The delete key in the empty field. Returns whether it did anything.
    let onDelete: () -> Bool
    let onEscape: () -> Void
    /// Something else has the keyboard now.
    let onLeave: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = Field()
        field.focus = focus
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        // Otherwise a long text would make the panel wider.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        focus.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.view = self
        if field.placeholderString != label {
            field.placeholderString = label
            field.setAccessibilityLabel(label)
            field.toolTip = help
            field.setAccessibilityHelp(help)
        }
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    private final class Field: NSTextField {
        weak var focus: KeywordFieldFocus?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                focus?.fieldDidMoveToWindow()
            }
        }
    }

    /// AppKit calls it when something happens in the field.
    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var view: KeywordTextField

        init(_ view: KeywordTextField) { self.view = view }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField {
                view.onChange(field.stringValue)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            view.onLeave()
        }

        /// AppKit names what a key means for a text. True means that it is done.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveDown(_:)): return view.onMove(true)
            case #selector(NSResponder.moveUp(_:)): return view.onMove(false)
            case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty: return view.onDelete()
            case #selector(NSResponder.insertNewline(_:)): view.onReturn()
            case #selector(NSResponder.cancelOperation(_:)): view.onEscape()
            default: return false
            }
            return true
        }
    }
}
