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

    #expect(ThumbnailGridMetrics.thumbnailSide(layout: .filmstrip, requested: 160) == 72)
    let filmstrip = ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 300)
    #expect(filmstrip.width == 80)
    #expect(filmstrip.height == 96)
}

// features/browsing/smallest-window.feature. The window itself is tested in
// SmallestWindowTests, with the scroll bars that the Mac happens to use.
@MainActor
@Test func filmstripHasRoomForAPermanentScrollBar() {
    // `#expect` calls a `Double` and an equal `CGFloat` different, so all are `Double`.
    let cell = Double(ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 160).height)
    let bar = Double(NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
    #expect(ThumbnailGridMetrics.filmstripHeight(scrollerStyle: .overlay) == cell + 8)
    #expect(ThumbnailGridMetrics.filmstripHeight(scrollerStyle: .legacy) == cell + 8 + bar)
    // Never shown at the cost of the row of photos above it.
    let enough = ThumbnailGridMetrics.fitsFilmstrip
    let least = (0...2_000).map(Double.init).first { enough($0, .overlay) } ?? 0
    #expect(enough(least + bar, .legacy))
    #expect(!enough(least + bar - 1, .legacy))
}
