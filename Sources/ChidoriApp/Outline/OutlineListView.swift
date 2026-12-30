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
    /// Whether something else keeps the keyboard, such as a field above the list. Neither a click nor
    /// Tab gives it to the list then.
    var leavesKeyboard = false {
        // `OutlineRowWithoutKeyboard` draws it.
        didSet { selectionHighlightStyle = leavesKeyboard ? .none : .regular }
    }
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
    /// No row is indented further than this.
    var farthestIndentation = CGFloat.infinity

    /// How much further than that AppKit would indent a row.
    private func excess(ofRow row: Int) -> CGFloat {
        farthestIndentation == .infinity
            ? 0 : max(0, CGFloat(level(forRow: row)) * indentationPerLevel - farthestIndentation)
    }

    /// Where the space of a row's symbol and name begins while the list isn't scrolled sideways.
    func start(ofRow row: Int) -> CGFloat { super.frameOfCell(atColumn: 0, row: row).minX - excess(ofRow: row) }

    /// How much of that is scrolled out of view.
    func covered(ofRow row: Int) -> CGFloat { max(0, Self.firstLetter - (start(ofRow: row) - sideways)) }

    /// AppKit asks this wherever it puts a cell.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        frame.origin.x = max(Self.firstLetter, frame.minX - excess(ofRow: row) - sideways)
        frame.size.width = max(0, bounds.width - Self.margin - frame.minX)
        return frame
    }

    /// The same for a triangle.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        super.frameOfOutlineCell(atRow: row).offsetBy(dx: -excess(ofRow: row) - sideways, dy: 0)
    }

    /// AppKit would scroll sideways too, because the list isn't at the start of what it scrolls.
    override func scrollRowToVisible(_ row: Int) {
        let scrollView = enclosingScrollView as? SidewaysScrollView
        let before = scrollView?.sideways
        super.scrollRowToVisible(row)
        if let before { scrollView?.scrollSideways(to: before) }
    }

    override var acceptsFirstResponder: Bool { !leavesKeyboard && super.acceptsFirstResponder }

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

/// A row that looks highlighted as if the list had the keyboard, because the keys that something else gets are
/// about it.
@MainActor
final class OutlineRowWithoutKeyboard: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("OutlineRowWithoutKeyboard")

    override var isEmphasized: Bool {
        get { true }
        // AppKit sets it whenever the keyboard goes elsewhere.
        set {}
    }

    /// AppKit, which draws no highlight here, also tells nobody about a new one.
    override var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else {
                return
            }
            needsDisplay = true
            for view in subviews {
                (view as? NSTableCellView)?.backgroundStyle = interiorBackgroundStyle
                // The triangle.
                (view as? NSButton)?.cell?.backgroundStyle = interiorBackgroundStyle
            }
        }
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }

    /// The highlight has the shape of AppKit's in a sidebar, but the darker blue of other lists, on which the
    /// small white number can be read. AppKit doesn't let a sidebar choose that, so the list has it draw none.
    override func drawBackground(in dirtyRect: NSRect) {
        if isSelected {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: OutlineListView.margin, dy: 0), xRadius: 8, yRadius: 8).fill()
        }
    }
}
