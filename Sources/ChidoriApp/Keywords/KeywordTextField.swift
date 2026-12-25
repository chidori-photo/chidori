import AppKit
import SwiftUI

/// Gives the keyboard to one of the panel's fields. The panel can still be hidden
/// then, so the field takes it as soon as it is in the window.
@MainActor
final class KeywordFieldFocus {
    weak var field: NSTextField?
    /// The panel's list, which stays if the field goes away.
    private weak var list: NSView?
    /// Set while the field isn't in the window yet.
    private var whenInWindow: (() -> Void)?

    var hasKeyboard: Bool { field?.currentEditor() != nil }

    /// Whether nothing else has taken the keyboard from the field. If its row goes away, the
    /// list gets it, where no key does anything.
    var canPassOnKeyboard: Bool {
        hasKeyboard || list.map { $0.window?.firstResponder === $0 } ?? false
    }

    /// - Parameter action: What to do once the field has the keyboard.
    func takeKeyboard(then action: @escaping () -> Void = {}) {
        guard let field, let window = field.window else {
            whenInWindow = action
            return
        }
        whenInWindow = nil
        // Not again while it is edited, because that would select the text.
        if field.currentEditor() == nil {
            window.makeFirstResponder(field)
        }
        action()
    }

    /// Gives the keyboard to the field above the last rows of the panel's list, which stays
    /// where it is. Far down, the field has no view. The list makes one as soon as it scrolls
    /// there, and keeps it while the field has the keyboard. macOS draws the window only after
    /// all of this.
    ///
    /// - Parameter other: Another field of the panel. It knows the list if this one never had a
    ///   view, because it was too far down when the panel appeared.
    /// - Returns: Whether the field has the keyboard now.
    func takeKeyboard(rowsBelow: Int, inListOf other: KeywordFieldFocus) -> Bool {
        guard field?.window == nil else {
            takeKeyboard()
            return true
        }
        guard let list = (list ?? other.list) as? NSTableView, let scrollView = list.enclosingScrollView else {
            return false
        }
        let place = scrollView.contentView.bounds.origin
        // The list only guesses how high a row is until it has a view. So the rows in view can
        // be somewhere else afterwards, and the list goes back to the first one of them.
        let topRow = list.rows(in: list.visibleRect).location
        let distance = place.y - list.rect(ofRow: topRow).minY
        list.scrollRowToVisible(list.numberOfRows - rowsBelow - 1)
        list.layoutSubtreeIfNeeded()
        let hasView = field?.window != nil
        if hasView {
            takeKeyboard()
        }
        scrollView.contentView.scroll(to: NSPoint(x: place.x, y: list.rect(ofRow: topRow).minY + distance))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        return hasView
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
        list = field?.enclosingScrollView?.documentView
        guard whenInWindow != nil else {
            return
        }
        // A moment later, because a list that scrolls to the field can put another view in its
        // place right away.
        Task {
            if let whenInWindow {
                takeKeyboard(then: whenInWindow)
            }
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
    /// Whether it has the magnifying glass of a field for searching.
    var isSearch = false
    var isEnabled = true
    let onChange: (String) -> Void
    /// Whether there was something to move in. Otherwise the key moves in the text.
    let onMove: (_ forward: Bool) -> Bool
    /// The right and the left arrow key, and whether they did anything in the list.
    var onStep: (_ into: Bool) -> Bool = { _ in false }
    let onReturn: () -> Void
    var onOptionReturn: () -> Void = {}
    /// The delete key in the empty field. Returns whether it did anything.
    let onDelete: () -> Bool
    /// ⌘⌫, and whether it did anything. Otherwise it deletes text. The menu bar has this key
    /// too, but can learn of a highlighted keyword later than the field.
    var onCommandDelete: () -> Bool = { false }
    let onEscape: () -> Void
    /// Something else has the keyboard now.
    let onLeave: () -> Void
    /// It isn't enabled anymore and had the keyboard, which has to go somewhere.
    var onTurnedOff: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = makeField()
        field.delegate = context.coordinator
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        // Otherwise a long text would make the panel wider.
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        focus.field = field
        return field
    }

    private func makeField() -> NSTextField {
        if isSearch {
            let field = SearchField()
            field.focus = focus
            return field
        }
        let field = Field()
        field.focus = focus
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.view = self
        if field.placeholderString != label || field.toolTip != help {
            field.placeholderString = label
            field.setAccessibilityLabel(label)
            field.toolTip = help
            field.setAccessibilityHelp(help)
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if field.isEnabled != isEnabled {
            // Only when it is turned off: one that was off has no editor.
            let hadKeyboard = field.currentEditor() != nil
            field.isEnabled = isEnabled
            if hadKeyboard {
                // A moment later, because nothing that views read may change during an update.
                Task { onTurnedOff() }
            }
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

    /// The same with a magnifying glass, and a button that empties it. AppKit's field for
    /// that is a class of its own.
    private final class SearchField: NSSearchField {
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
            case #selector(NSResponder.moveRight(_:)): return view.onStep(true)
            case #selector(NSResponder.moveLeft(_:)): return view.onStep(false)
            case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty: return view.onDelete()
            case #selector(NSResponder.deleteToBeginningOfLine(_:)): return view.onCommandDelete()
            case #selector(NSResponder.insertNewline(_:)): view.onReturn()
            // What macOS calls Return together with Option.
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): view.onOptionReturn()
            case #selector(NSResponder.cancelOperation(_:)): view.onEscape()
            default: return false
            }
            return true
        }
    }
}

extension NSApplication {
    /// Whether the key that is being handled is one that the user holds down.
    var isKeyHeldDown: Bool { currentEvent?.type == .keyDown && currentEvent?.isARepeat == true }
}
