import AppKit

/// Scroll view that reports layout changes, so that the list always has its width.
@MainActor
final class OutlineScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    /// The heading above the first row, if there is one.
    var heading: NSView?
    /// The part of the content that was in view before the height changed, until the next layout. By
    /// then, AppKit may have scrolled.
    var inViewBefore: NSRect?

    /// Otherwise macOS scrolls without waiting for the main thread, and what stays at the edge of the
    /// view would come after it, a moment later.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        if inViewBefore == nil, newSize.height != frame.height { inViewBefore = contentView.bounds }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        onLayout?()
    }

    /// AppKit only names the list and the scroll bars.
    override func accessibilityChildren() -> [Any]? {
        (heading.map { [$0] } ?? []) + (super.accessibilityChildren() ?? [])
    }
}

/// What scrolls, with a place for a heading above the first row.
///
/// Sideways, only the names scroll. The list has the width of the view and is moved along, so that it
/// stays where it is on the screen, with its highlights and what stands at the end of its rows.
///
/// Its insets stay as they are, because macOS fades all rows in them, as it does under the toolbar.
@MainActor
final class OutlineClipView: NSClipView {
    var headingHeight: CGFloat = 0
    /// The place that shows the heading right below the toolbar. The first row is at 0.
    var start: CGFloat { -contentInsets.top - headingHeight }
    /// The place that shows the last row, or the start if all rows fit.
    var end: CGFloat { max(start, documentRect.maxY - bounds.height) }
    /// What the longest name needs, or the width of the view if that is more.
    var contentWidth: CGFloat = 0

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var allowed = super.constrainBoundsRect(proposedBounds)
        let firstRowAtTop = -contentInsets.top
        if headingHeight > 0, proposedBounds.minY <= firstRowAtTop {
            // Going up to the first row, such as with the arrow keys, ends at the heading.
            let goesToFirstRow = proposedBounds.minY == firstRowAtTop && bounds.minY > firstRowAtTop
            allowed.origin.y = goesToFirstRow ? start : max(proposedBounds.minY, start)
        }
        allowed.origin.y = min(allowed.minY, end)
        // `super` knows only the width of the list.
        let pixels = window?.backingScaleFactor ?? 2
        let x = min(max(proposedBounds.minX, 0), max(0, contentWidth - proposedBounds.width))
        allowed.origin.x = (x * pixels).rounded() / pixels
        return allowed
    }

    /// The height of the heading and all rows, with the space below them.
    var contentHeight: () -> CGFloat = { 0 }

    /// What scrolls. The scroll bar and a trackpad go from one end of it to the other.
    ///
    /// AppKit leaves out the heading. And it makes the list itself as high as the view, sometimes higher
    /// by the toolbar, so that one whose rows all fit could be scrolled.
    override var documentRect: NSRect {
        var content = super.documentRect
        content.origin = NSPoint(x: 0, y: -headingHeight)
        content.size.width = max(contentWidth, bounds.width)
        content.size.height = contentHeight()
        return content
    }
}
