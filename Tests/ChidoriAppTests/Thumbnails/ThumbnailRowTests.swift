// Covers features/thumbnails/grid-rows.feature.
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let sliderSizes = Array(stride(
    from: ThumbnailGridMetrics.minimumSide, through: ThumbnailGridMetrics.maximumSide,
    by: ThumbnailGridMetrics.sizeStep))

/// From the narrowest grid, beside the widest sidebar, to a very large display.
@Test func rowsAreFilledAtEveryWidthAndSize() {
    for requested in sliderSizes {
        var last: ThumbnailGridMetrics.GridRow?
        var problems: [String] = []
        for width in stride(from: 404.0, through: 3_000, by: 1) {
            let row = ThumbnailGridMetrics.gridRow(width: width, requested: requested)
            let used = Double(row.columns) * (row.side + 8) + Double(row.columns - 1) * 12
            let left = width - 32 - used
            let isInRange = (96...320).contains(row.side)
            // Another column comes only when it fits, or at the slider's end.
            let grows = row.side >= requested || (width - 32 - Double(row.columns - 2) * 12)
                / Double(row.columns - 1) - 8 >= 320
            let isSmooth = last.map { $0.columns != row.columns || (0...1).contains(row.side - $0.side) } ?? true
            if left < 0 || left >= Double(row.columns) || row.side != row.side.rounded()
                || !isInRange || !grows || !isSmooth {
                problems.append("\(width): \(row)")
            }
            last = row
        }
        #expect(problems.isEmpty, "\(requested): \(problems.prefix(3))")
    }
}

/// Otherwise it could come and go without end: it makes the thumbnails smaller, and
/// then they fit without it.
@MainActor
@Test func aPermanentScrollBarDoesNotChangeTheSize() throws {
    let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    func cellWidth(contentWidth: CGFloat) throws -> CGFloat {
        let photos = PhotoCount(200)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 600))
        scrollView.scrollerStyle = .legacy
        let view = NSCollectionView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 600))
        view.collectionViewLayout = ThumbnailGridLayout()
        view.dataSource = photos
        scrollView.documentView = view
        view.setFrameSize(NSSize(width: contentWidth, height: 600))
        view.collectionViewLayout?.invalidateLayout()
        view.layoutSubtreeIfNeeded()
        return try #require(view.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame.width
    }
    #expect(try cellWidth(contentWidth: 1_000) == cellWidth(contentWidth: 1_000 - bar))
}

private final class PhotoCount: NSObject, NSCollectionViewDataSource {
    private let count: Int

    init(_ count: Int) { self.count = count }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        NSCollectionViewItem()
    }
}

extension WindowTests {
    private func frame(_ index: Int, _ app: HostedApp) throws -> NSRect {
        try #require(try app.grid().layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
    }

    /// The window of 1440 by 900 points has 848 below its toolbar.
    @Test func theGapsStayNarrowInEveryWindow() async throws {
        for (size, columns, whole) in [(NSSize(width: 1_440, height: 848), 6, 12), (HostedApp.smallest, 2, 2)] {
            let app = await HostedApp(PreviewFixtures.makeModel(), size: size)
            defer { app.close() }
            // The last row has one photo less than the others.
            let count = columns * 40 - 1
            try await app.showPhotos(count)
            let first = try frame(0, app)
            for index in 0..<count {
                let cell = try frame(index, app)
                #expect(cell.minX == first.minX + CGFloat(index % columns) * (first.width + 12), "\(index) in \(size)")
                #expect(cell.minY == first.minY + CGFloat(index / columns) * (first.height + 12), "\(index) in \(size)")
                #expect(cell.size == first.size, "\(index) in \(size)")
            }
            #expect(first == first.integral)
            #expect(first.minX == 16)
            let end = try app.grid().bounds.width - frame(columns - 1, app).maxX
            #expect((16..<16 + CGFloat(columns) + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
                .contains(end), "\(end) in \(size)")
            #expect(try app.showsFullRow(), "in \(size)")

            // The photo itself fills its cell, and the names are below it.
            let grid = try app.grid()
            let cell = try #require(grid.item(at: IndexPath(item: 0, section: 0)))
            let picture = try #require(cell.view.subviews.first { $0 is NSImageView })
            #expect(picture.frame.size == NSSize(width: first.width - 8, height: first.width - 8))
            #expect(cell.view.subviews.allSatisfy { cell.view.bounds.contains($0.frame) })

            let area = try app.uncoveredGridFrame()
            let inView = try grid.indexPathsForVisibleItems().filter { path in
                let cell = try app.cellFrame(ofItem: path.item)
                return area.contains(NSRect(
                    x: cell.minX + 4, y: cell.maxY - cell.width + 4, width: cell.width - 8, height: cell.width - 8))
            }
            #expect(inView.count >= whole, "in \(size)")
        }
    }

    @Test func resizingKeepsThePlaceTheSelectionAndThePictures() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(10_000)
        let picture = ThumbnailState.loaded(try thumbnailData(.landscape))
        app.model.thumbnailStates = Dictionary(uniqueKeysWithValues: (10_001...20_000).map { (Int64($0), picture) })
        try app.scrollGrid(to: 200_000)
        await app.settle()
        // Selecting it here scrolls the grid to it.
        let selected = Int64(10_001 + (try app.photosInView().range.lowerBound))
        app.model.chooseItem(selected)
        await app.settle()
        let before = try app.photosInView()
        let first = before.range.lowerBound
        func image() throws -> NSImage? {
            let cell = try #require(try app.grid().item(at: IndexPath(item: first, section: 0)))
            return cell.view.subviews.compactMap { $0 as? NSImageView }.first?.image
        }
        let shown = try #require(try image())
        let width = try frame(0, app).width
        var widths: Set<CGFloat> = []
        // Narrower step by step, as when dragging the window's edge, and back.
        for windowWidth in Array(stride(from: 1_430.0, through: 1_200, by: -23)) + [1_440] {
            await app.resize(to: NSSize(width: windowWidth, height: 848))
            let now = try app.photosInView()
            #expect(now.range.contains(first), "photo \(first) is in \(now.range) at \(windowWidth)")
            #expect(try image() === shown, "not decoded anew at \(windowWidth)")
            #expect(app.model.selectedItemID == selected)
            widths.insert(try frame(0, app).width)
        }
        #expect(widths.count > 3, "the size follows the width")
        #expect(try frame(0, app).width == width)
        #expect(try app.photosInView().range == before.range, "ends where it began")
    }

    @Test func theSizeSliderKeepsThePlace() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(10_000)
        try app.scrollGrid(to: 200_000)
        await app.settle()
        let before = try app.photosInView().range
        for size in [320.0, 96, 240, 160] {
            app.model.setThumbnailSize(size)
            await app.settle()
            #expect(try app.photosInView().range.contains(before.lowerBound), "at \(size)")
        }
        #expect(try app.photosInView().range == before, "ends where it began")
    }
}
#endif
