import AppKit

/// Tells about the keys that a list doesn't use by itself, and when it gets the keyboard. It also draws
/// the names and triangles where they are scrolled to.
@MainActor
final class OutlineListView: NSOutlineView {
    /// Returns false if nobody wants it.
    var onReturn: (() -> Bool)?
    var onEscape: (() -> Void)?
    var onCommandDelete: (() -> Void)?
    var onKeyboard: ((Bool) -> Void)?
    var takesKeyboard = false
    /// Gets the row that a key has highlighted.
    var onKeyRow: ((Int) -> Void)?

    /// How far the names are scrolled to the left.
    var sideways: CGFloat = 0
    /// What a sidebar leaves free on each side of a highlight.
    static let margin: CGFloat = 10
    /// How far to the left a scrolled name can be seen: as far from the edge of the highlight as the
    /// number at the other end.
    static let firstLetter = margin + 4

    /// Where the space of a row's symbol and name begins while the list isn't scrolled sideways.
    func start(ofRow row: Int) -> CGFloat { super.frameOfCell(atColumn: 0, row: row).minX }

    /// How much of that is scrolled out of view.
    func covered(ofRow row: Int) -> CGFloat { max(0, Self.firstLetter - (start(ofRow: row) - sideways)) }

    /// AppKit asks this wherever it puts a cell.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        frame.origin.x = max(Self.firstLetter, frame.minX - sideways)
        frame.size.width = max(0, bounds.width - Self.margin - frame.minX)
        return frame
    }

    /// The same for a triangle.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        super.frameOfOutlineCell(atRow: row).offsetBy(dx: -sideways, dy: 0)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            onKeyboard?(false)
        } else if takesKeyboard {
            window?.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let hasKeyboard = super.becomeFirstResponder()
        if hasKeyboard { onKeyboard?(true) }
        return hasKeyboard
    }

    override func resignFirstResponder() -> Bool {
        let gaveUp = super.resignFirstResponder()
        if gaveUp { onKeyboard?(false) }
        return gaveUp
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\r", onReturn?() == true {
            return
        }
        if event.charactersIgnoringModifiers == "\u{1b}", let onEscape {
            onEscape()
            return
        }
        if event.specialKey == .delete, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let onCommandDelete {
            onCommandDelete()
            return
        }
        let before = selectedRowIndexes
        super.keyDown(with: event)
        selectedRowIndexes.subtracting(before).last.map { onKeyRow?($0) }
    }
}
