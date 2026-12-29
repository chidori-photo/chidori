import AppKit

/// Arranges the grid's thumbnails so that each row fills the width.
///
/// AppKit's own `NSCollectionViewFlowLayout` puts the space that is left in a row
/// between its cells, and goes through all rows again for each new width. Here all
/// cells have the same size, so the place of each follows from its number alone.
/// However many photos there are, another width is one calculation, and scrolling
/// asks only for the cells in view.
final class ThumbnailGridLayout: NSCollectionViewLayout {
    /// Called with the width that the rows have, while AppKit lays out the grid.
    var onRowWidth: ((Double) -> Void)?

    /// The size that the user chose.
    var requestedSide = ThumbnailGridMetrics.defaultSide {
        didSet {
            if requestedSide != oldValue {
                invalidateLayout()
            }
        }
    }

    private var row = ThumbnailGridMetrics.gridRow(width: 0, requested: ThumbnailGridMetrics.defaultSide)
    private var itemCount = 0
    private var width: CGFloat = 0
    /// The width that the collection view is about to get.
    private var nextWidth: CGFloat?
    /// Set only while `hold` runs.
    private var heldWidth: CGFloat?

    private var cellSize: CGSize { ThumbnailGridMetrics.gridCellSize(side: row.side) }
    /// From the top of one row to the top of the next.
    var rowHeight: CGFloat { cellSize.height + ThumbnailGridMetrics.gap }
    private var columnWidth: CGFloat { cellSize.width + ThumbnailGridMetrics.gap }

    /// AppKit calls this before it uses the layout for the first time, and again
    /// after `invalidateLayout`.
    override func prepare() {
        super.prepare()
        guard let collectionView else {
            return
        }
        itemCount = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        width = heldWidth ?? nextWidth ?? collectionView.bounds.width
        nextWidth = nil
        let rowWidth = rowWidth(in: width)
        row = ThumbnailGridMetrics.gridRow(width: rowWidth, requested: requestedSide)
        onRowWidth?(rowWidth)
    }

    /// Runs `body` with the rows of a collection view that is this wide, whatever width AppKit gives it
    /// meanwhile. After that, its own width counts again.
    func hold(width: CGFloat, while body: () -> Void) {
        heldWidth = width
        invalidateLayout()
        body()
        heldWidth = nil
    }

    override var collectionViewContentSize: NSSize {
        let rows = (itemCount + row.columns - 1) / row.columns
        let height = rows == 0 ? 0 : CGFloat(rows) * rowHeight - ThumbnailGridMetrics.gap
        return NSSize(width: width, height: height + 2 * ThumbnailGridMetrics.gridInset)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard (0..<itemCount).contains(indexPath.item) else {
            return nil
        }
        let place = indexPath.item.quotientAndRemainder(dividingBy: row.columns)
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(
            x: ThumbnailGridMetrics.gridInset + CGFloat(place.remainder) * columnWidth,
            y: ThumbnailGridMetrics.gridInset + CGFloat(place.quotient) * rowHeight,
            width: cellSize.width,
            height: cellSize.height
        )
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0, !rect.isEmpty else {
            return []
        }
        let lastRow = (itemCount - 1) / row.columns
        // Limited before the conversion, because `Int` can't hold every `CGFloat`.
        func rowNumber(at y: CGFloat) -> Int {
            Int(min(max((y - ThumbnailGridMetrics.gridInset) / rowHeight, 0), CGFloat(lastRow)))
        }
        let first = rowNumber(at: rect.minY) * row.columns
        let end = min((rowNumber(at: rect.maxY) + 1) * row.columns, itemCount)
        return (first..<end)
            .compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
            .filter { $0.frame.intersects(rect) }
    }

    /// Only another width puts the cells elsewhere. Scrolling changes nothing.
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != width
    }

    /// AppKit arranges the cells anew before the collection view has its new width.
    override func invalidationContext(forBoundsChange newBounds: NSRect) -> NSCollectionViewLayoutInvalidationContext {
        nextWidth = newBounds.width
        return super.invalidationContext(forBoundsChange: newBounds)
    }

    /// How wide the rows are while the grid is this wide: less what a permanent scroll bar
    /// will take once there is one. Without this, the bar would make the thumbnails smaller,
    /// all of them could then fit without the bar, and it would come and go without end.
    func rowWidth(in width: CGFloat) -> CGFloat {
        guard let scrollView = collectionView?.enclosingScrollView,
              scrollView.scrollerStyle == .legacy else {
            return width
        }
        let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        return max(0, width - max(0, bar - (scrollView.bounds.width - width)))
    }
}
