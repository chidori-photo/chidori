// Covers features/thumbnails/grid-rows.feature and, for the steps from one size to the
// next, features/thumbnails/thumbnail-size-slider.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
@testable import ChidoriApp

private let sizes = Array(stride(from: 96.0, through: 320, by: 16))

/// From the narrowest grid, beside the widest sidebar, to a very large display.
@Test func rowsAreFilledAtEveryWidthAndSize() {
    for requested in sizes {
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

/// Each number of columns is one size to choose. None is left out, and choosing one
/// gives just that one.
@Test func theSizesToChooseFromAreAllDifferent() {
    var problems: [String] = []
    for width in stride(from: 404.0, through: 3_000, by: 1) {
        let choices = ThumbnailGridMetrics.columnChoices(width: width)
        // The width of a cell with these columns, without rounding.
        func side(_ columns: Int) -> Double { (width - 20) / Double(columns) - 20 }
        let rows = choices.map { ThumbnailGridMetrics.gridRow(width: width, columns: $0) }
        let areChosen = rows.allSatisfy { ThumbnailGridMetrics.gridRow(width: width, requested: $0.side) == $0 }
        let getSmaller = zip(rows, rows.dropFirst()).allSatisfy { $0.side > $1.side }
        let areComplete = side(choices.lowerBound - 1) > 320 && side(choices.upperBound + 1) < 96
        if !areChosen || !getSmaller || !areComplete || !rows.allSatisfy({ (96...320).contains($0.side) }) {
            problems.append("\(width): \(rows)")
        }
    }
    #expect(problems.isEmpty, "\(problems.prefix(3))")
}

/// A size that was just chosen stays when the window gets a little narrower or wider.
@Test func aChosenSizeHasRoomToSpare() {
    var problems: [String] = []
    for width in stride(from: 460.0, through: 2_400, by: 1) {
        for columns in ThumbnailGridMetrics.columnChoices(width: width) {
            let requested = ThumbnailGridMetrics.requestedSide(width: width, columns: columns)
            let found = [-3.0, 0, 3].map {
                ThumbnailGridMetrics.gridRow(width: width + $0, requested: requested).columns
            }
            // At both ends, another width can have other choices.
            let choices = [-3.0, 3].map { ThumbnailGridMetrics.columnChoices(width: width + $0) }
            if found[1] != columns
                || zip([found[0], found[2]], choices).contains(where: { $1.contains(columns) && $0 != columns }) {
                problems.append("\(width), \(columns) columns: \(found)")
            }
        }
    }
    #expect(problems.isEmpty, "\(problems.count): \(problems.prefix(3))")
}

/// Otherwise it could come and go without end: it makes the thumbnails smaller, and
/// then they fit without it.
@MainActor
@Test func aPermanentScrollBarDoesNotChangeTheSize() throws {
    let bar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    /// The width of a cell, and that of the rows as the model gets it.
    func widths(contentWidth: CGFloat) throws -> [CGFloat] {
        let photos = PhotoCount(200)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 600))
        scrollView.scrollerStyle = .legacy
        let view = NSCollectionView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 600))
        let layout = ThumbnailGridLayout()
        var rowWidth: Double = 0
        layout.onRowWidth = { rowWidth = $0 }
        view.collectionViewLayout = layout
        view.dataSource = photos
        scrollView.documentView = view
        view.setFrameSize(NSSize(width: contentWidth, height: 600))
        view.collectionViewLayout?.invalidateLayout()
        view.layoutSubtreeIfNeeded()
        return [try #require(view.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame.width, rowWidth]
    }
    #expect(try widths(contentWidth: 1_000) == widths(contentWidth: 1_000 - bar))
}

/// Scrolling goes through this for each step, however many photos there are.
@MainActor
@Test func onlyAnotherWidthArrangesThePhotosAnew() throws {
    let photos = PhotoCount(3_500_000)
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1_000, height: 600))
    scrollView.scrollerStyle = .overlay
    let view = NSCollectionView(frame: scrollView.bounds)
    let layout = ThumbnailGridLayout()
    var widths: [Double] = []
    layout.onRowWidth = { widths.append($0) }
    view.collectionViewLayout = layout
    view.dataSource = photos
    scrollView.documentView = view
    let window = NSWindow(contentRect: scrollView.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = scrollView
    window.layoutIfNeeded()
    #expect(widths.last == 1_000)
    widths = []
    for y in stride(from: 0.0, through: 100_000, by: 10_000) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        window.layoutIfNeeded()
    }
    #expect(widths.isEmpty)
    window.setContentSize(NSSize(width: 900, height: 600))
    window.layoutIfNeeded()
    #expect(widths.last == 900)
    #expect(try #require(layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))).frame.width == 208)
}

private final class PhotoCount: NSObject, NSCollectionViewDataSource {
    private let count: Int

    init(_ count: Int) { self.count = count }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        NSCollectionViewItem()
    }
}

/// The three ways to change the size.
private enum SizeControl: CaseIterable {
    case menu, key, slider
}

@MainActor
private extension HostedApp {
    func frame(_ index: Int) throws -> NSRect {
        try #require(try grid().layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
    }

    /// Counted in the grid itself.
    func drawnColumns() throws -> Int {
        let first = try frame(0)
        return try grid().collectionViewLayout?.layoutAttributesForElements(in: first.insetBy(dx: -10_000, dy: 0)).count ?? 0
    }

    func slider() throws -> NSObject {
        var slider: NSObject?
        _ = try controls(["AXSlider"], named: { element in
            slider = element
            return ""
        })
        return try #require(slider)
    }

    /// Waits until the grid draws so many columns, and the slider stands there and says
    /// their size.
    func waitForColumns(_ columns: Int) async {
        await waitUntil {
            self.window.layoutIfNeeded()
            guard (try? self.drawnColumns()) == columns, let side = try? self.frame(0).width - 8 else {
                return false
            }
            guard let slider = try? self.slider() else {
                return false
            }
            return slider.value(forKey: "accessibilityValueDescription") as? String == "\(Int(side)) points"
                && slider.value(forKey: "accessibilityValue") as? Double == -Double(columns)
        }
    }

    func waitForRange(_ choices: ClosedRange<Int>) async throws {
        await waitUntil { self.model.gridWidth > 0 }
        try #require(model.columnChoices == choices)
    }

    func isEnabled(larger: Bool) throws -> Bool {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.keyEquivalent == (larger ? "=" : "-") }).isEnabled
    }

    func change(_ control: SizeControl, larger: Bool) throws {
        let key = larger ? "=" : "-"
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: control == .menu ? .command : [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
        switch control {
        case .menu:
            let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
            menu.update()
            _ = menu.performKeyEquivalent(with: event)
        case .key:
            try grid().keyDown(with: event)
        case .slider:
            // What VoiceOver does.
            _ = try slider().perform(Selector((larger ? "accessibilityPerformIncrement" : "accessibilityPerformDecrement")))
        }
    }

    /// Waits until the photos at this place have cells.
    func scrollGridAndWait(to y: CGFloat) async throws {
        try scrollGrid(to: y)
        await waitUntil {
            self.window.layoutIfNeeded()
            return (try? self.photosInView().range.lowerBound).map { $0 > 0 } == true
        }
    }
}

extension WindowTests {
    @Test(arguments: [
        (1_440, 848, true, false, 4...10),
        (1_440, 848, false, false, 5...12),
        (960, 500, true, false, 2...5),
        (960, 500, true, true, 2...3),
        (960, 500, false, true, 3...6),
    ])
    func eachStepChangesTheColumnsByOne(
        width: Double, height: Double, hasSidebar: Bool, hasPanel: Bool, choices: ClosedRange<Int>
    ) async throws {
        let model = PreviewFixtures.makeModel()
        model.showsRightPanel = hasPanel
        let app = await HostedApp(model, size: HostedApp.size(width: width, height: height))
        defer { app.close() }
        try await app.showPhotos(200)
        if !hasSidebar {
            try await app.toggleSidebar(photosStartAt: 0)
        }
        for control in SizeControl.allCases {
            app.model.thumbnailSize = 320
            // Another range would keep the test waiting for columns that never come.
            try await app.waitForRange(choices)
            await app.waitForColumns(choices.lowerBound)
            for larger in [false, true] {
                let order = larger ? Array(choices.reversed()) : Array(choices)
                for columns in order.dropFirst() {
                    #expect(try app.isEnabled(larger: larger), "before \(columns) with \(control)")
                    try app.change(control, larger: larger)
                    await app.waitForColumns(columns)
                }
                // At the end, nothing goes on.
                #expect(try !app.isEnabled(larger: larger))
                let end = app.model.thumbnailSize
                try app.change(control, larger: larger)
                #expect(app.model.thumbnailSize == end, "\(control)")
            }
        }
    }

    @Test func aFormerWidthBringsBackTheChosenSize() async throws {
        let large = HostedApp.size(width: 1_440, height: 848)
        let app = await HostedApp(PreviewFixtures.makeModel(), size: large)
        defer { app.close() }
        try await app.showPhotos(200)
        await app.waitForColumns(6)
        app.model.stepThumbnailSize(-1)
        app.model.stepThumbnailSize(-1)
        await app.waitForColumns(8)
        let chosen = try app.frame(0).width

        await app.resize(to: HostedApp.smallest)
        await app.waitForColumns(4)
        #expect(try app.frame(0).width != chosen)
        // The slider is at this stop already.
        app.model.chooseColumns(4)
        await app.resize(to: large)
        await app.waitForColumns(8)
        #expect(try app.frame(0).width == chosen)
    }

    /// Of the topmost photo, up to half can be covered. That half of a large one is
    /// more than the whole height of a small one.
    @Test func aHalfCoveredPhotoStaysInViewWhenItGetsSmall() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: HostedApp.size(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(10_000)
        app.model.thumbnailSize = 320
        await app.waitForColumns(4)
        let index = 400
        let cell = try app.frame(index)
        let clip = try #require(app.grid().enclosingScrollView)
        let covered = ThumbnailGridView.Coordinator.uncoveredRect(of: clip).minY - clip.contentView.bounds.minY
        try app.scrollGrid(to: cell.minY + cell.height * 0.45 - covered)
        #expect(app.model.browserScrollAnchors[.grid]?.itemID == Int64(10_001 + index))
        app.model.thumbnailSize = 96
        await app.waitForColumns(10)
        #expect(try app.cellFrame(ofItem: index).intersects(app.uncoveredGridFrame()))
    }

    @Test func withoutPhotosThereIsNoSizeToChoose() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        await app.waitForColumns(3)
        #expect(app.model.canStepThumbnailSize(-1))
        app.model.openLoupe()
        #expect(!app.model.canStepThumbnailSize(-1))
        app.model.closeLoupe()
        #expect(app.model.canStepThumbnailSize(-1))
        func sliderIs(enabled: Bool) async {
            await waitUntil {
                (try? app.slider().value(forKey: "accessibilityEnabled") as? Bool) == enabled
            }
        }
        await sliderIs(enabled: true)
        let contents = try #require(app.model.folderContents)
        let folder = contents.folder
        let notIndexed = Folder(
            id: folder.id, volumeID: folder.volumeID, parentID: folder.parentID, path: folder.path,
            indexState: .notIndexed, colorLabel: nil, failure: nil)
        // The first has no photos, and the second shows a message in their place.
        for (folder, itemIDs) in [(folder, []), (notIndexed, contents.snapshot.itemIDs)] {
            app.model.folderContents = OpenFolderContents(
                folder: folder,
                snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs),
                loadedItems: contents.loadedItems)
            #expect(!app.model.canStepThumbnailSize(-1))
            await sliderIs(enabled: false)
        }
    }

    /// The window of 1440 by 900 points has 848 below its toolbar.
    @Test func theGapsStayNarrowInEveryWindow() async throws {
        for (size, showsPanel, columns, whole) in [
            (HostedApp.size(width: 1_440, height: 848), false, 6, 18),
            (HostedApp.smallest, false, 3, 3), (HostedApp.smallest, true, 2, 2),
        ] {
            let model = PreviewFixtures.makeModel()
            model.showsRightPanel = showsPanel
            let app = await HostedApp(model, size: size)
            defer { app.close() }
            // The last row has one photo less than the others.
            let count = columns * 40 - 1
            try await app.showPhotos(count)
            #expect(app.filmstrip != nil, "in \(size)")
            let first = try app.frame(0)
            for index in 0..<count {
                let cell = try app.frame(index)
                #expect(cell.minX == first.minX + CGFloat(index % columns) * (first.width + 12), "\(index) in \(size)")
                #expect(cell.minY == first.minY + CGFloat(index / columns) * (first.height + 12), "\(index) in \(size)")
                #expect(cell.size == first.size, "\(index) in \(size)")
            }
            #expect(first == first.integral)
            #expect(first.minX == 16)
            let end = try app.grid().bounds.width - app.frame(columns - 1).maxX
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
        let app = await HostedApp(PreviewFixtures.makeModel(), size: HostedApp.size(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(10_000)
        let picture = ThumbnailState.loaded(try thumbnailData(.landscape))
        app.model.thumbnailStates = Dictionary(uniqueKeysWithValues: (10_001...20_000).map { (Int64($0), picture) })
        try await app.scrollGridAndWait(to: 200_000)
        // Selecting it here scrolls the grid to it.
        let index = try app.photosInView().range.lowerBound
        let selected = Int64(10_001 + index)
        app.model.chooseItem(selected)
        await waitUntil { (try? app.selectedCells(in: app.grid())) == [index] }
        let before = try app.photosInView()
        let first = before.range.lowerBound
        func image() throws -> NSImage? {
            let cell = try #require(try app.grid().item(at: IndexPath(item: first, section: 0)))
            return cell.view.subviews.compactMap { $0 as? NSImageView }.first?.image
        }
        let width = try app.frame(0).width
        // When memory is short, macOS empties the grid's `NSCache` at any moment, and then the
        // photos are rightly decoded anew. If resizing did that, it would do it in every round.
        var keepsPicture = false
        for _ in 1...3 where !keepsPicture {
            let shown = try #require(try image())
            keepsPicture = true
            var widths: Set<CGFloat> = []
            // Narrower step by step, as when dragging the window's edge, and back.
            for windowWidth in Array(stride(from: 1_430.0, through: 1_200, by: -23)) + [1_440] {
                await app.resize(to: HostedApp.size(width: windowWidth, height: 848))
                let now = try app.photosInView()
                #expect(now.range.contains(first), "photo \(first) is in \(now.range) at \(windowWidth)")
                if try image() !== shown {
                    keepsPicture = false
                }
                #expect(app.model.selectedItemID == selected)
                widths.insert(try app.frame(0).width)
            }
            #expect(widths.count > 3, "the size follows the width")
            #expect(try app.frame(0).width == width)
            #expect(try app.photosInView().range == before.range, "ends where it began")
        }
        #expect(keepsPicture, "resizing decodes the photos anew")
    }

    @Test func theSizeSliderKeepsThePlace() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: HostedApp.size(width: 1_440, height: 848))
        defer { app.close() }
        try await app.showPhotos(10_000)
        try await app.scrollGridAndWait(to: 200_000)
        let before = try app.photosInView().range
        // From end to end, and back to the default.
        for (size, columns) in [(320.0, 4), (96, 10), (240, 4), (160, 6)] {
            app.model.thumbnailSize = size
            await app.waitForColumns(columns)
            #expect(try app.photosInView().range.contains(before.lowerBound), "at \(size)")
        }
        #expect(try app.photosInView().range == before, "ends where it began")
    }
}
#endif
