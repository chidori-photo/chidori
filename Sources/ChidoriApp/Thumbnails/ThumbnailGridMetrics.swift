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
    /// show or hide the filmstrip.
    @MainActor
    static func fitsFilmstrip(inHeight height: Double, scrollerStyle: NSScroller.Style) -> Bool {
        let row = cellSize(layout: .grid, requested: defaultSide).height
        return height >= row + 2 * gridInset + gridToolbarHeight
            + filmstripHeight(scrollerStyle: scrollerStyle)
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

    /// The size of a cell, whatever it shows: the thumbnail with a margin on
    /// each side, and its two lines of text, or one in the filmstrip.
    static func cellSize(
        layout: ThumbnailGridViewLayout,
        requested: Double
    ) -> CGSize {
        let side = thumbnailSide(layout: layout, requested: requested)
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
