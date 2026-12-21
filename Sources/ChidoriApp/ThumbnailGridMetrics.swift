import CoreGraphics
import Foundation

enum ThumbnailGridMetrics {
    static let minimumSide: Double = 96
    static let maximumSide: Double = 320
    static let defaultSide: Double = 160
    static let filmstripSide: Double = 152

    static func clampedSide(_ requested: Double) -> Double {
        requested
    }

    static func thumbnailSide(layout: ThumbnailGridViewLayout, requested: Double) -> Double {
        requested
    }

    static func cellSize(layout: ThumbnailGridViewLayout, requested: Double) -> CGSize {
        CGSize(width: 0, height: 0)
    }
}

extension AppModel {
    func setThumbnailSize(_ requested: Double) {
    }
}
