import AppKit
import CoreGraphics
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
@Test func thumbnailSizeDefaultsAndClampsToSliderRange() {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    #expect(model.thumbnailSize == ThumbnailGridMetrics.defaultSide)
    #expect(model.thumbnailSize == 160)

    model.setThumbnailSize(50)
    #expect(model.thumbnailSize == 96)
    model.setThumbnailSize(500)
    #expect(model.thumbnailSize == 320)
    model.setThumbnailSize(224)
    #expect(model.thumbnailSize == 224)
}

/// View > Larger Thumbnails and Smaller Thumbnails.
@MainActor
@Test func theViewMenuChangesTheThumbnailSizeWithinTheSlidersRange() {
    let model = AppModel(openEnvironment: { throw AppStartupError.unexpected })
    model.stepThumbnailSize(1)
    #expect(model.thumbnailSize == 192)
    model.stepThumbnailSize(-1)
    #expect(model.thumbnailSize == 160)
    for (step, end) in [(1, ThumbnailGridMetrics.maximumSide), (-1, ThumbnailGridMetrics.minimumSide)] {
        while model.canStepThumbnailSize(step) {
            model.stepThumbnailSize(step)
        }
        #expect(model.thumbnailSize == end)
        #expect(model.canStepThumbnailSize(-step))
    }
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

    #expect(ThumbnailGridMetrics.thumbnailSide(layout: .filmstrip, requested: 160) == 152)
    let filmstrip = ThumbnailGridMetrics.cellSize(layout: .filmstrip, requested: 300)
    #expect(filmstrip.width == 160)
    #expect(filmstrip.height == 190)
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
