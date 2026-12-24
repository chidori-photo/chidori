import AppKit
import CoreGraphics
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// The steps from one size to the next are tested in ThumbnailRowTests.

@MainActor
@Test func theThumbnailsHaveAMediumSizeAtFirst() {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    #expect(model.thumbnailSize == 160)
    // Before there is a grid, there is nothing to choose.
    #expect(!model.canStepThumbnailSize(1))
    #expect(!model.canStepThumbnailSize(-1))
}

@Test func thumbnailGridMetricsMapSliderSideToGridAndFilmstripCells() {
    #expect(ThumbnailGridMetrics.thumbnailSide(layout: .grid, requested: 160) == 160)
    let grid = ThumbnailGridMetrics.cellSize(layout: .grid, requested: 160)
    #expect(grid.width == 168)
    #expect(grid.height == 198)

    let small = ThumbnailGridMetrics.cellSize(layout: .grid, requested: 10)
    #expect(small.width == 104)
    #expect(small.height == 134)

    let large = ThumbnailGridMetrics.cellSize(layout: .grid, requested: 999)
    #expect(large.width == 328)
    #expect(large.height == 358)

    // One line of text at any size, also where the grid has two.
    #expect(ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 72) == CGSize(width: 80, height: 96))
    #expect(ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 120) == CGSize(width: 128, height: 144))
}

// features/browsing/smallest-window.feature. The window itself is tested in
// SmallestWindowTests, with the scroll bars that the Mac happens to use.
@MainActor
@Test func filmstripHasRoomForAPermanentScrollBar() {
    // `#expect` calls a `Double` and an equal `CGFloat` different, so all are `Double`.
    let cell = Double(ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 90).height)
    let bar = Double(NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
    #expect(ThumbnailGridMetrics.filmstripHeight(side: 90, scrollerStyle: .overlay) == cell + 8)
    #expect(ThumbnailGridMetrics.filmstripHeight(side: 90, scrollerStyle: .legacy) == cell + 8 + bar)
    // Never shown at the cost of the row of photos above it.
    let largest = ThumbnailGridMetrics.largestFilmstripSide
    let least = (0...2_000).map(Double.init).first { largest($0, .overlay) != nil } ?? 0
    #expect(largest(least, .overlay) == ThumbnailGridMetrics.minimumFilmstripSide)
    #expect(largest(least + 10.5, .overlay) == ThumbnailGridMetrics.minimumFilmstripSide + 10)
    #expect(largest(least + bar, .legacy) == ThumbnailGridMetrics.minimumFilmstripSide)
    #expect(largest(least + bar - 1, .legacy) == nil)
    #expect(largest(2_000, .overlay) == ThumbnailGridMetrics.maximumFilmstripSide)
}
