import AppKit
import SwiftUI

/// Shows the list of a tree with a heading above it, and knows where that is scrolled to.
///
/// Up and down, the rows stay where they are on the screen when the view gets another height, or other
/// rows appear above them. Sideways, only the names scroll.
@MainActor
final class OutlineScrollView: NSScrollView {
    let list = OutlineListView()
    /// Runs after each layout. Whoever knows the names and nodes then calls `fitList`, `keepRowsOnScreen`
    /// and `keepAtStart`, in this order.
    var onLayout: (() -> Void)?

    private let clipView = OutlineClipView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
    /// The heading above the first row, if there is one.
    private var heading: NSView?
    /// The part of the content that was in view before the height changed, until the next layout. By
    /// then, AppKit may have scrolled.
    private var inViewBefore: NSRect?
    /// Where the list began when it was laid out last, or nil before it had a height.
    private var laidOutStart: CGFloat?
    /// Where the upper edge was then, from the lower edge of the window, and how high the window was.
    private var laidOutPlace: (top: CGFloat, windowHeight: CGFloat)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureViews()
    }

    private func configureViews() {
        column.resizingMask = .autoresizingMask
        column.width = 260
        list.addTableColumn(column)
        list.outlineTableColumn = column
        list.headerView = nil
        list.intercellSpacing = NSSize(width: 0, height: 0)
        list.rowHeight = OutlinePresentationMetrics.rowHeight
        list.indentationPerLevel = OutlinePresentationMetrics.indentationPerLevel
        list.columnAutoresizingStyle = .noColumnAutoresizing
        // The look of a sidebar, with rounded selections and an inset.
        list.style = .sourceList
        list.allowsMultipleSelection = true
        list.allowsEmptySelection = true
        list.autosaveExpandedItems = false
        list.backgroundColor = .clear
        list.usesAlternatingRowBackgroundColors = false

        clipView.contentHeight = { [weak self] in self?.rowsHeight ?? 0 }
        contentView = clipView
        documentView = list
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
        // AppKit tells this at once, whatever has scrolled, so all of it is drawn together.
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clipView)
    }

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

    /// Puts a heading above the first row. It scrolls with the rows, so it never covers one, and
    /// the rows can still go on under the window's toolbar.
    ///
    /// The clip view is what scrolls: all views in it move together. It counts from the first row,
    /// so what is above that has a negative place.
    func setHeading(_ view: NSHostingView<some View>) {
        // SwiftUI would keep its text out from under the toolbar.
        view.safeAreaRegions = []
        view.frame = NSRect(
            x: 0, y: -SectionHeadingMetrics.height, width: clipView.bounds.width, height: SectionHeadingMetrics.height)
        view.autoresizingMask = .width
        clipView.addSubview(view)
        clipView.headingHeight = view.frame.height
        heading = view
    }

    /// The height of the heading and all rows, with the space below them. AppKit works out the place of the last
    /// one without looking at the others, because all are equally high.
    var rowsHeight: CGFloat {
        let last = list.numberOfRows - 1
        return clipView.headingHeight + (last < 0 ? 0 : list.rect(ofRow: last).maxY + OutlinePresentationMetrics.spaceBelowRows)
    }

    /// How much a permanent scroll bar below the rows takes, if there is one.
    var scrollBarHeight: CGFloat {
        frame.height - contentSize.height
    }

    // MARK: - Up and down

    /// Whether it has had a height yet. Before that, it can't scroll to a row.
    var isLaidOut: Bool { laidOutStart != nil }

    /// Scrolls so that the row under the pointer is still there after `change`, or else the first one
    /// in view. AppKit keeps the distance from the top instead, so rows that appear
    /// further up would push everything down.
    ///
    /// - Parameter newRow: Finds the row after the change, from AppKit's item for it before.
    func keepingRowsInPlace(_ change: () -> Void, newRow: (_ item: Any) -> Int?) {
        // Below the toolbar, which covers rows.
        let top = clipView.bounds.minY + clipView.contentInsets.top
        // At the start, the heading stays in view.
        let stayingRow = rowUnderPointer ?? (top > 0 ? list.row(at: NSPoint(x: 1, y: top)) : -1)
        guard let item = list.item(atRow: stayingRow) else {
            change()
            return
        }
        let oldY = list.rect(ofRow: stayingRow).minY
        change()
        guard let newRow = newRow(item) else {
            return
        }
        let distance = list.rect(ofRow: newRow).minY - oldY
        if distance != 0 {
            scroll(toHeight: clipView.bounds.minY + distance)
        }
    }

    /// The row that a click would go to now.
    private var rowUnderPointer: Int? {
        guard let window = list.window else {
            return nil
        }
        let point = list.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        var inView = clipView.bounds
        // The list isn't scrolled sideways, only what is in it.
        inView.origin = NSPoint(x: 0, y: inView.minY + clipView.contentInsets.top)
        inView.size.height -= clipView.contentInsets.top
        let row = inView.contains(point) ? list.row(at: point) : -1
        return row < 0 ? nil : row
    }

    /// Leaves the rows where they are on the screen when the list gets higher or lower: its upper or
    /// lower edge only covers them or uncovers more, as the line between the folders and the
    /// collections does. AppKit would move all rows along with the upper edge.
    ///
    /// What is open or selected stays as far in view as it was. At the start and the end of the list,
    /// the rows move as little as possible. With another height of the window, the list moves as a
    /// whole, and the rows with it.
    ///
    /// - Parameter openRow: The row that stays in view as the selected ones do, if any.
    func keepRowsOnScreen(openRow: () -> Int?) {
        let before = inViewBefore
        inViewBefore = nil
        guard let window, clipView.bounds.height > 0 else {
            laidOutPlace = nil
            return
        }
        let place = (top: convert(bounds, to: nil).maxY, windowHeight: window.frame.height)
        let oldPlace = laidOutPlace
        laidOutPlace = place
        guard var before, let oldPlace else {
            return
        }
        var y = before.minY
        if oldPlace.windowHeight == place.windowHeight {
            y += oldPlace.top - place.top
        }
        // The toolbar covers the rest.
        let covered = clipView.contentInsets.top
        before.origin = NSPoint(x: 0, y: before.minY + covered)
        before.size.height -= covered
        // Where the list can begin. Each row that stays in view leaves less of it, unless there is no
        // room for that one too.
        let height = clipView.bounds.height
        var places = clipView.start...clipView.end
        let selected = Range(list.rows(in: before))?.filter(list.isRowSelected) ?? []
        for row in selected + (openRow().map { [$0] } ?? []) {
            let part = list.rect(ofRow: row).intersection(before)
            guard !part.isEmpty, part.height <= height - covered else {
                continue
            }
            let showingIt = part.maxY - height...part.minY - covered
            if places.overlaps(showingIt) { places = places.clamped(to: showingIt) }
        }
        y = min(max(y, places.lowerBound), places.upperBound)
        if y != clipView.bounds.minY {
            scroll(toHeight: y)
        }
    }

    /// Shows the heading and the first rows until something scrolls away from them. The toolbar
    /// covers the list only once it is in the window.
    ///
    /// - Returns: Whether it has a height, and so can scroll to a row now.
    func keepAtStart() -> Bool {
        guard clipView.bounds.height > 0 else {
            return false
        }
        let start = clipView.start
        if laidOutStart.map({ clipView.bounds.minY <= $0 && $0 != start }) ?? true {
            scroll(toHeight: start)
        }
        laidOutStart = start
        return true
    }

    private func scroll(toHeight y: CGFloat) {
        clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: y))
        reflectScrolledClipView(clipView)
    }

    // MARK: - Sideways

    /// Gives the list the width of the view, all rows the same indentation, and the names as much room to
    /// scroll sideways as the longest one needs.
    ///
    /// - Parameters:
    ///   - names: What the longest name of each level needs, with what stands at the end of its row.
    ///   - roomAtEnd: What the end of a row usually needs.
    func fitList(names: [CGFloat], roomAtEnd: CGFloat) {
        let viewport = contentSize.width
        // NSOutlineView extends its cell views 16 pt past the column width, and
        // a sidebar draws the selection 10 pt narrower than the row on each side.
        // Without room for both, a right-aligned detail would stand outside the
        // selection.
        let columnWidth = max(0, viewport - 16 - OutlineListView.margin)
        if abs(column.width - columnWidth) > 0.5 {
            column.width = columnWidth
        }
        if abs(list.frame.width - viewport) > 0.5 {
            list.setFrameSize(NSSize(width: viewport, height: list.frame.height))
        }
        var width: CGFloat = 0
        if list.numberOfRows > 0 {
            let besideNames = list.start(ofRow: 0) + OutlineRowCellView.spaceBesideName + OutlineListView.margin
            let step = OutlineIndentation.step(
                width: viewport - besideNames, depth: names.count - 1, roomAtEnd: roomAtEnd)
            if list.indentationPerLevel != step {
                list.indentationPerLevel = step
            }
            for (level, name) in names.enumerated() {
                width = max(width, (besideNames + CGFloat(level) * step + name).rounded(.up))
            }
        }
        // Only if there is something to see, or a Mac that always shows scroll bars would have one here
        // for nothing.
        let scrolls = width > viewport
        if hasHorizontalScroller != scrolls {
            hasHorizontalScroller = scrolls
            invalidateIntrinsicContentSize()
        }
        if clipView.contentWidth != width {
            clipView.contentWidth = width
            scrollSideways(to: clipView.bounds.minX)
            reflectScrolledClipView(clipView)
        }
        placeNames()
    }

    @objc private func boundsChanged() {
        if clipView.bounds.minX != list.sideways {
            placeNames()
        }
    }

    /// Puts the names and triangles where they are scrolled to, and the list and its heading back into view.
    private func placeNames() {
        list.sideways = clipView.bounds.minX
        for view in [list, heading].compactMap(\.self) where view.frame.minX != list.sideways {
            view.setFrameOrigin(NSPoint(x: list.sideways, y: view.frame.minY))
        }
        list.enumerateAvailableRowViews { rowView, row in
            self.placeName(in: rowView, row: row)
        }
    }

    /// Also for a row that comes into view while the list is scrolled sideways.
    func placeName(in rowView: NSTableRowView, row: Int) {
        guard row >= 0, rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? OutlineRowCellView else {
            return
        }
        cell.frame = rowView.convert(list.frameOfCell(atColumn: 0, row: row), from: list)
        cell.scrollSideways(covered: list.covered(ofRow: row), isScrolled: list.sideways > 0)
        if let triangle = rowView.subviews.first(where: { $0.identifier == NSOutlineView.disclosureButtonIdentifier }) {
            triangle.frame = rowView.convert(list.frameOfOutlineCell(atRow: row), from: list)
            // It would stick out of the highlight.
            triangle.isHidden = triangle.frame.midX < OutlineListView.firstLetter
        }
    }

    /// Scrolls sideways if the start of the row's name isn't in view.
    func showName(ofRow row: Int) {
        let start = list.start(ofRow: row)
        // How far the list has to be scrolled at least for three letters, and at most for the first one.
        let least = start + OutlineRowCellView.spaceBesideName + OutlineRowCellView.leastNameWidth
            - (list.bounds.width - OutlineListView.margin)
        let most = max(0, start - OutlineListView.firstLetter)
        scrollSideways(to: min(max(clipView.bounds.minX, least), most))
    }

    private func scrollSideways(to x: CGFloat) {
        var place = clipView.bounds
        place.origin.x = x
        place.origin.x = clipView.constrainBoundsRect(place).minX
        if place.minX != clipView.bounds.minX {
            clipView.scroll(to: place.origin)
            reflectScrolledClipView(clipView)
        }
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
