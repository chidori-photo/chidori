import AppKit
import Foundation

/// Pure layout metrics for the recycled thumbnail grid and filmstrip.
enum ThumbnailGridMetrics {
    static let minimumSide: Double = 96
    static let maximumSide: Double = 320
    static let defaultSide: Double = 160
    static let sizeStep: Double = 16
    /// About half the size of the grid's thumbnails, so that the strip shows many
    /// neighbors and leaves the window to the photos above it.
    static let filmstripSide: Double = 72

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

    /// The toolbar that floats over the lower edge of the grid.
    static let gridToolbarHeight: Double = 44

    /// Whether the grid still shows a full row of thumbnails when the filmstrip
    /// is below it. Counts with the default size: moving the size slider must not
    /// show or hide the filmstrip. Neither must the width, so this takes the largest
    /// size that the thumbnails get while they fill the rows.
    @MainActor
    static func fitsFilmstrip(inHeight height: Double, scrollerStyle: NSScroller.Style) -> Bool {
        let row = gridCellSize(side: largestDefaultSide).height
        return height >= row + 2 * gridInset + gridToolbarHeight
            + filmstripHeight(scrollerStyle: scrollerStyle)
    }

    /// Two columns of the default size, in a width that is one point too small for a
    /// third. Every other number of columns leaves less to each. (The smallest window
    /// has room for two.)
    private static let largestDefaultSide: Double = {
        let narrowest = 2 * gridInset + 3 * (defaultSide + 2 * margin) + 2 * gap
        return gridRow(width: narrowest - 1, requested: defaultSide).side
    }()

    /// How the thumbnails share the width of a row.
    struct GridRow: Equatable {
        let columns: Int
        /// In whole points, so that cells begin and end on whole pixels.
        let side: Double

        /// From the first cell to the last. Less than a point for each column is left.
        var width: Double {
            Double(columns) * (side + 2 * margin + gap) - gap
        }
    }

    /// As many columns as have room at the requested size, which then grow to fill
    /// the row. If that made them larger than the slider goes, there is one more
    /// column: a thumbnail has no more pixels to show.
    static func gridRow(width: Double, requested: Double) -> GridRow {
        // Each cell counts with the gap after it. The last one has none.
        let available = (width - 2 * gridInset).rounded(.down) + gap
        let around = 2 * margin + gap
        let fitting = (available / (clampedSide(requested) + around)).rounded(.down)
        let needed = (available / (maximumSide + around)).rounded(.up)
        let columns = max(1, fitting, needed)
        return GridRow(
            columns: Int(columns),
            side: clampedSide((available / columns).rounded(.down) - around)
        )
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

extension AppModel {
    /// Makes the thumbnails larger or smaller by two steps of the slider for each
    /// step given.
    func stepThumbnailSize(_ steps: Int) {
        setThumbnailSize(thumbnailSize + Double(steps) * 2 * ThumbnailGridMetrics.sizeStep)
    }

    /// Whether that would change anything.
    func canStepThumbnailSize(_ steps: Int) -> Bool {
        steps > 0
            ? thumbnailSize < ThumbnailGridMetrics.maximumSide
            : thumbnailSize > ThumbnailGridMetrics.minimumSide
    }

    /// Updates the grid thumbnail side length, clamped to the slider range.
    func setThumbnailSize(_ requested: Double) {
        thumbnailSize = ThumbnailGridMetrics.clampedSide(requested)
    }
}
