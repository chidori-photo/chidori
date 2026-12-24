import AppKit
import Foundation

/// Pure layout metrics for the recycled thumbnail grid and filmstrip.
enum ThumbnailGridMetrics {
    static let minimumSide: Double = 96
    static let maximumSide: Double = 320
    static let defaultSide: Double = 160
    /// About half the size of the grid's thumbnails, so that the strip shows many
    /// neighbors and leaves the window to the photos above it.
    static let filmstripSide: Double = 72
    static let minimumFilmstripSide: Double = 72
    static let maximumFilmstripSide: Double = 144

    /// Space in a cell around the thumbnail.
    static let margin: Double = 4
    /// The line with the name, and the one below it with label and state.
    static let nameHeight: Double = 16
    static let captionHeight: Double = 14
    /// The only line in the filmstrip, for label, state and what else tells the
    /// photos apart. It is filled below the active photo.
    static let filmstripCaptionHeight: Double = 16

    /// Space around the grid's cells.
    static let gridInset: Double = 16
    /// Space between two cells.
    static let gap: Double = 12
    /// The filmstrip's cells with 4 points above and below, and a scroll bar that
    /// is always visible. One that appears while scrolling lies over the cells.
    @MainActor
    static func filmstripHeight(scrollerStyle: NSScroller.Style) -> Double {
        let cells = cellSize(layout: .filmstrip, requested: filmstripSide).height + 8
        return scrollerStyle == .legacy
            ? cells + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            : cells
    }

    // Not built yet: the filmstrip has one height.

    @MainActor
    static func filmstripHeight(side: Double, scrollerStyle: NSScroller.Style) -> Double {
        filmstripHeight(scrollerStyle: scrollerStyle)
    }

    @MainActor
    static func largestFilmstripSide(inHeight height: Double, scrollerStyle: NSScroller.Style) -> Double? {
        fitsFilmstrip(inHeight: height, scrollerStyle: scrollerStyle) ? filmstripSide : nil
    }

    /// The toolbar that floats over the lower edge of the grid.
    static let gridToolbarHeight: Double = 44

    /// What a full row of thumbnails needs, with the space above it and the toolbar
    /// over the grid's lower edge.
    ///
    /// It counts with the default size: moving the size slider must not show or hide
    /// the filmstrip or change the messages' height. Neither must the width, so this
    /// takes the largest size that the thumbnails get while they fill the rows.
    static let fullRowHeight = gridInset + gridCellSize(side: largestDefaultSide).height + gridToolbarHeight

    /// Whether the grid still shows a full row when the filmstrip is below it.
    @MainActor
    static func fitsFilmstrip(inHeight height: Double, scrollerStyle: NSScroller.Style) -> Bool {
        height >= fullRowHeight + gridInset + filmstripHeight(scrollerStyle: scrollerStyle)
    }

    /// Two columns of the default size, in a width that is one point too small for a
    /// third. Every other number of columns leaves less to each. (The smallest window
    /// has room for two.)
    private static let largestDefaultSide: Double = {
        let narrowest = 2 * gridInset + 3 * (defaultSide + 2 * margin) + 2 * gap
        return gridRow(width: narrowest - 1, requested: defaultSide).side
    }()

    /// How the thumbnails share the width of a row. Less than a point for each column
    /// is left at its end.
    struct GridRow: Equatable {
        let columns: Int
        /// In whole points, so that cells begin and end on whole pixels.
        let side: Double
    }

    /// What a column takes besides the thumbnail.
    private static let aroundSide = 2 * margin + gap

    /// Each cell counts with the gap after it. The last one has none.
    private static func available(width: Double) -> Double {
        (width - 2 * gridInset).rounded(.down) + gap
    }

    /// As many columns as have room at the requested size, which then grow to fill
    /// the row. If that made them larger than the slider goes, there is one more
    /// column: a thumbnail has no more pixels to show.
    static func gridRow(width: Double, requested: Double) -> GridRow {
        let available = available(width: width)
        let fitting = (available / (clampedSide(requested) + aroundSide)).rounded(.down)
        let needed = (available / (maximumSide + aroundSide)).rounded(.up)
        return gridRow(width: width, columns: Int(max(1, fitting, needed)))
    }

    /// So many columns that fill the row.
    static func gridRow(width: Double, columns: Int) -> GridRow {
        GridRow(
            columns: columns,
            side: clampedSide((available(width: width) / Double(columns)).rounded(.down) - aroundSide)
        )
    }

    /// The size to ask for so that a row of this width has so many columns. It lies in the
    /// middle of those that give them. The size that is drawn wouldn't do, because in a
    /// window one point narrower the last column would have no room.
    static func requestedSide(width: Double, columns: Int) -> Double {
        // One column more may leave less than the smallest size. Unlike the drawn sizes,
        // it counts as it is, or the middle could lie too close to one of them.
        let next = available(width: width) / Double(columns + 1) - aroundSide
        return clampedSide((gridRow(width: width, columns: columns).side + next) / 2)
    }

    /// How many columns a row of this width can have, from the largest thumbnails to
    /// the smallest.
    static func columnChoices(width: Double) -> ClosedRange<Int> {
        gridRow(width: width, requested: maximumSide).columns
            ... gridRow(width: width, requested: minimumSide).columns
    }

    static func clampedSide(_ requested: Double) -> Double {
        guard requested.isFinite else {
            return defaultSide
        }
        return min(max(requested, minimumSide), maximumSide)
    }

    static func thumbnailSide(
        layout: ThumbnailGridViewLayout,
        requested: Double
    ) -> Double {
        switch layout {
        case .grid:
            return clampedSide(requested)
        case .filmstrip:
            return filmstripSide
        }
    }

    /// Whether the name is below a thumbnail of this size. The filmstrip has no
    /// names, and its thumbnails are smaller than any in the grid.
    static func showsName(side: Double) -> Bool {
        side >= minimumSide
    }

    /// The size of a cell before the rows are filled, whatever it shows.
    static func cellSize(
        layout: ThumbnailGridViewLayout,
        requested: Double
    ) -> CGSize {
        gridCellSize(side: thumbnailSide(layout: layout, requested: requested))
    }

    /// The thumbnail with a margin on each side, and its two lines of text, or one
    /// in the filmstrip.
    static func gridCellSize(side: Double) -> CGSize {
        let textHeight = showsName(side: side) ? nameHeight + captionHeight : filmstripCaptionHeight
        return CGSize(
            width: side + 2 * margin,
            height: side + 2 * margin + textHeight
        )
    }
}
