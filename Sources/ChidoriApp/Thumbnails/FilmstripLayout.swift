import AppKit

/// Puts the filmstrip's thumbnails side by side in one row.
///
/// AppKit's flow layout could do that, but puts the cells in the middle of the strip's
/// former height when both change in one step, as they do while the user drags its edge.
/// Here the place of each follows from its number alone, as in `ThumbnailGridLayout`.
///
/// It is still a kind of flow layout, because `NSCollectionView` gets wider than its scroll
/// view only for one that scrolls sideways.
final class FilmstripLayout: NSCollectionViewFlowLayout {
    /// The size of the thumbnails.
    var side: Double {
        didSet {
            if side != oldValue {
                invalidateLayout()
            }
        }
    }

    private var itemCount = 0
    private var cellSize: CGSize { ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: side) }
    /// From the start of one cell to the start of the next.
    private var pitch: CGFloat { cellSize.width + ThumbnailGridMetrics.gap }

    init(side: Double) {
        self.side = side
        super.init()
        scrollDirection = .horizontal
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Doesn't call `super`, which would arrange the cells in its own way.
    override func prepare() {
        itemCount = collectionView.map { $0.numberOfSections > 0 ? $0.numberOfItems(inSection: 0) : 0 } ?? 0
    }

    override var collectionViewContentSize: NSSize {
        let width = itemCount == 0 ? 0 : CGFloat(itemCount) * pitch - ThumbnailGridMetrics.gap
        return NSSize(
            width: width + 2 * ThumbnailGridMetrics.gridInset,
            height: cellSize.height + 2 * ThumbnailGridMetrics.filmstripInset)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard (0..<itemCount).contains(indexPath.item) else {
            return nil
        }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(
            origin: NSPoint(
                x: ThumbnailGridMetrics.gridInset + CGFloat(indexPath.item) * pitch,
                y: ThumbnailGridMetrics.filmstripInset),
            size: cellSize)
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0, !rect.isEmpty else {
            return []
        }
        return (item(at: rect.minX)...item(at: rect.maxX))
            .compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
            .filter { $0.frame.intersects(rect) }
    }

    /// The photo at this place, or the nearest one before it. Only if there are photos.
    private func item(at x: CGFloat) -> Int {
        // Limited before the conversion, because `Int` can't hold every `CGFloat`.
        Int(min(max((x - ThumbnailGridMetrics.gridInset) / pitch, 0), CGFloat(itemCount - 1)))
    }

    /// Neither scrolling nor another size of the window moves a cell.
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        false
    }
}
