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
    /// Gets the item that the user has closed with everything inside, which an Option-click on its
    /// triangle does.
    var onCloseInside: ((Any?) -> Void)?
    /// Whether AppKit is doing that now.
    private(set) var isClosingInside = false
    /// Tells after a drop that what AppKit opened under the drag stays open.
    var onDragLeavesOpen: (() -> Void)?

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

    /// AppKit calls this for an Option-click and for the key too, and tells its delegate nothing about
    /// `collapseChildren`.
    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        isClosingInside = collapseChildren
        super.collapseItem(item, collapseChildren: collapseChildren)
        isClosingInside = false
        if collapseChildren { onCloseInside?(item) }
    }

    /// A drag opens what it rests on. AppKit asks this when the drag leaves the list or ends in it. A
    /// moment after a yes, it closes all of that again.
    override func shouldCollapseAutoExpandedItems(forDeposited deposited: Bool) -> Bool {
        let closes = super.shouldCollapseAutoExpandedItems(forDeposited: deposited)
        if !closes { onDragLeavesOpen?() }
        return closes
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
