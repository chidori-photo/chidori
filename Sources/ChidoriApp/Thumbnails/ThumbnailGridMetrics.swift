import AppKit
import Foundation

/// Pure layout metrics for the recycled thumbnail grid and filmstrip.
enum ThumbnailGridMetrics {
    static let minimumSide: Double = 96
    static let maximumSide: Double = 320
    static let defaultSide: Double = 160
    /// The filmstrip's thumbnails, whose size the user chooses by dragging the strip's
    /// upper edge. At first about half as large as the grid's, so that the strip shows
    /// many neighbors and leaves the window to the photos above it. The
    /// Filmstrip Size Rule in docs/design/grid.md has the reasons for the limits.
    static let minimumFilmstripSide: Double = 72
    static let maximumFilmstripSide: Double = 144
    static let defaultFilmstripSide = minimumFilmstripSide
    /// How much taller or shorter one step of the menu or VoiceOver makes them.
    static let filmstripStep: Double = 8

    /// Space in a cell around the thumbnail. The outline of a selected photo fills it.
    static let margin: Double = 4
    /// The line with the name, and the one below it with label and state.
    static let nameHeight: Double = 16
    static let captionHeight: Double = 14
    /// The only line in the filmstrip, for rating, label and state. It is filled below the active photo.
    static let filmstripCaptionHeight: Double = 16

    /// Space around the grid's cells.
    static let gridInset: Double = 16
    /// Space between two cells.
    static let gap: Double = 12
    /// Space above and below the filmstrip's cells.
    static let filmstripInset: Double = 4

    /// The filmstrip's cells with the space around them, and a scroll bar that is
    /// always visible. One that appears while scrolling lies over the cells.
    @MainActor
    static func filmstripHeight(side: Double, scrollerStyle: NSScroller.Style) -> Double {
        side + aroundFilmstripSide(scrollerStyle: scrollerStyle)
    }

    /// What the filmstrip's height has besides the thumbnails.
    @MainActor
    private static func aroundFilmstripSide(scrollerStyle: NSScroller.Style) -> Double {
        let bar = scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return 2 * margin + filmstripCaptionHeight + 2 * filmstripInset + bar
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

    /// The largest thumbnails that the filmstrip can have while the grid above it still
    /// shows a full row. Nil if even the smallest ones leave no room for that.
    @MainActor
    static func largestFilmstripSide(inHeight height: Double, scrollerStyle: NSScroller.Style) -> Double? {
        let room = height - fullRowHeight - gridInset - aroundFilmstripSide(scrollerStyle: scrollerStyle)
        return room < minimumFilmstripSide ? nil : min(room.rounded(.down), maximumFilmstripSide)
    }

    /// The nearest size that the filmstrip can have, in whole points. For anything that
    /// isn't a number, the one it has at first.
    static func clampedFilmstripSide(_ requested: Double) -> Double {
        guard requested.isFinite else {
            return defaultFilmstripSide
        }
        return min(max(requested.rounded(), minimumFilmstripSide), maximumFilmstripSide)
    }

    /// Two columns of the default size, in a width that is one point too small for a
    /// third. Every other number of columns leaves less to each. (With the right panel,
    /// the smallest window has room for two.)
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
            return clampedFilmstripSide(requested)
        }
    }

    /// The size of a cell before the rows are filled, whatever it shows.
    static func cellSize(
        layout: ThumbnailGridViewLayout,
        requested: Double
    ) -> CGSize {
        let side = thumbnailSide(layout: layout, requested: requested)
        switch layout {
        case .grid:
            return gridCellSize(side: side)
        case .filmstrip:
            return cellSize(side: side, textHeight: filmstripCaptionHeight)
        }
    }

    /// The thumbnail with its two lines of text.
    static func gridCellSize(side: Double) -> CGSize {
        cellSize(side: side, textHeight: nameHeight + captionHeight)
    }

    /// The thumbnail with a margin on each side, and the text below it.
    private static func cellSize(side: Double, textHeight: Double) -> CGSize {
        CGSize(width: side + 2 * margin, height: side + 2 * margin + textHeight)
    }
}
