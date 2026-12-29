import AppKit

/// Shows a list with levels whose names scroll sideways, while what stands beside them stays in view.
///
/// So the list is never wider than the view. `SidewaysClipView` tells the scroll view that there is more,
/// and with each step sideways, the list is moved along with the view, so that it stays where it is on the
/// screen. The list itself then draws its names further to the left.
@MainActor
class SidewaysScrollView: NSScrollView {
    private let sidewaysClipView: SidewaysClipView
    /// What stays where it is on the screen while the names scroll.
    var stayingViews: [NSView] = [] {
        didSet { didScrollSideways() }
    }
    private var placedAt: CGFloat = 0

    init(clipView: SidewaysClipView) {
        sidewaysClipView = clipView
        super.init(frame: .zero)
        contentView = clipView
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
        // AppKit tells this at once, whatever has scrolled, so all of it is drawn together.
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clipView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Otherwise macOS scrolls without waiting for the main thread, and what stays at the edge of the
    /// view would come after it, a moment later.
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    /// How far the names are scrolled to the left.
    var sideways: CGFloat { sidewaysClipView.bounds.minX }

    @objc private func boundsChanged() {
        if sideways != placedAt {
            didScrollSideways()
        }
    }

    /// Puts the list back into view. Whoever draws the names does it here too.
    func didScrollSideways() {
        placedAt = sideways
        for view in stayingViews where view.frame.minX != sideways {
            view.setFrameOrigin(NSPoint(x: sideways, y: view.frame.minY))
        }
    }

    /// Gives the names as much room to scroll sideways as this width needs.
    func setContentWidth(_ width: CGFloat) {
        // Only if there is something to see, or a Mac that always shows scroll bars would have one here
        // for nothing.
        let scrolls = width > contentSize.width
        if hasHorizontalScroller != scrolls {
            hasHorizontalScroller = scrolls
            invalidateIntrinsicContentSize()
        }
        if sidewaysClipView.contentWidth != width {
            sidewaysClipView.contentWidth = width
            scrollSideways(to: sideways)
            reflectScrolledClipView(sidewaysClipView)
        }
    }

    /// Scrolls sideways if the start of a name isn't in view.
    ///
    /// - Parameters:
    ///   - least: How far the list has to be scrolled for its first three letters.
    ///   - most: How far it can be scrolled until the first one is out of view.
    func showName(least: CGFloat, most: CGFloat) {
        scrollSideways(to: min(max(sideways, least), most))
    }

    /// Not beyond the start or the end.
    func scrollSideways(to x: CGFloat) {
        var place = sidewaysClipView.bounds
        place.origin.x = x
        place.origin.x = sidewaysClipView.constrainBoundsRect(place).minX
        if place.minX != sideways {
            sidewaysClipView.scroll(to: place.origin)
            reflectScrolledClipView(sidewaysClipView)
        }
    }
}

/// What scrolls, as wide as the longest name needs, although the list in it isn't.
@MainActor
class SidewaysClipView: NSClipView {
    /// What the longest name needs, or the width of the view if that is more.
    fileprivate(set) var contentWidth: CGFloat = 0

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var allowed = super.constrainBoundsRect(proposedBounds)
        // `super` knows only the width of the list.
        let pixels = window?.backingScaleFactor ?? 2
        let x = min(max(proposedBounds.minX, 0), max(0, contentWidth - proposedBounds.width))
        allowed.origin.x = (x * pixels).rounded() / pixels
        return allowed
    }

    /// The scroll bar and a trackpad go from one end of it to the other.
    override var documentRect: NSRect {
        var content = super.documentRect
        content.origin.x = 0
        content.size.width = max(contentWidth, bounds.width)
        return content
    }
}
