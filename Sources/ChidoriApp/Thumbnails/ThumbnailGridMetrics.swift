import CoreGraphics
import Foundation

/// Pure layout metrics for the recycled thumbnail grid and filmstrip.
enum ThumbnailGridMetrics {
    static let minimumSide: Double = 96
    static let maximumSide: Double = 320
    static let defaultSide: Double = 160
    static let filmstripSide: Double = 152

    /// Space around the grid's cells.
    static let gridInset: Double = 16
    /// The filmstrip's cells with 4 points above and below.
    static let filmstripHeight: Double = 198

    /// Whether the grid still shows a full row of thumbnails when the filmstrip
    /// is below it. Counts with the default size: moving the size slider must not
    /// show or hide the filmstrip.
    static func fitsFilmstrip(inHeight height: Double) -> Bool {
        let row = cellSize(layout: .grid, requested: defaultSide).height
        return height >= row + 2 * gridInset + filmstripHeight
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

    /// Cell footprint: an 8 pt horizontal margin and enough vertical room
    /// for the thumbnail plus its two caption lines.
    static func cellSize(
        layout: ThumbnailGridViewLayout,
        requested: Double
    ) -> CGSize {
        let side = thumbnailSide(layout: layout, requested: requested)
        return CGSize(width: side + 8, height: side + 38)
    }
}

extension AppModel {
    /// Updates the grid thumbnail side length, clamped to the slider range.
    func setThumbnailSize(_ requested: Double) {
        thumbnailSize = ThumbnailGridMetrics.clampedSide(requested)
    }
}
