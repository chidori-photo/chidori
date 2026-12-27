// Covers the size of the filmstrip in features/thumbnails/filmstrip.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let taller = "Taller Filmstrip"
private let shorter = "Shorter Filmstrip"

private let wholeWindow = NSSize(width: 1_440, height: 848)

@MainActor
private func openApp(
    size: NSSize = wholeWindow, isLoupe: Bool = false, photos: Int = 200,
    loader: NumberedPhotoLoader = NumberedPhotoLoader()
) async throws -> HostedApp {
    let app = await HostedApp(try makeLoupeModel(loader), size: size)
    try await app.showNumberedPhotos(photos)
    app.model.selectItem(10_003)
    if isLoupe { app.model.openLoupe() }
    await app.settle()
    return app
}

@MainActor
private extension HostedApp {
    func strip() throws -> NSCollectionView { try #require(filmstrip) }

    /// The size of the thumbnails that are drawn.
    func stripSide() throws -> CGFloat {
        let cells = try strip().visibleItems()
        let sides = Set(cells.map { $0.view.frame.width - 2 * CGFloat(ThumbnailGridMetrics.margin) })
        #expect(sides.count == 1)
        return try #require(sides.first)
    }

    /// The strip in the window, from its lower edge to the hairline.
    func stripFrame() throws -> NSRect {
        let area = try #require(try strip().enclosingScrollView)
        return area.convert(area.bounds, to: nil)
    }

    /// A place on the hairline above the strip.
    func edge() throws -> NSPoint {
        let strip = try stripFrame()
        return NSPoint(x: strip.midX, y: strip.maxY + 0.5)
    }

    /// Whether the edge gets a click there.
    func isEdge(at point: NSPoint) throws -> Bool {
        try view(at: point) is PaneEdgeView
    }

    /// The view that gets a click there.
    func view(at point: NSPoint) throws -> NSView? {
        let content = try #require(window.contentView)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point)
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    }

    /// A mouse wheel that turns in both directions. It counts lines, because macOS ends the
    /// test process for one that counts points, as a trackpad does, and has no window.
    func scroll(at point: NSPoint) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: -5, wheel2: -5, wheel3: 0))
        // It comes with the modifier keys that someone holds down on this Mac right now, and
        // with Shift, macOS turns the wheel sideways, where the grid has nothing to scroll.
        event.flags = []
        // Without a window, AppKit gives the place on the screen, counted from below.
        event.location = .zero
        let top = try #require(NSEvent(cgEvent: event)).locationInWindow.y
        event.location = CGPoint(x: point.x, y: top - point.y)
        return try #require(NSEvent(cgEvent: event))
    }

    /// Presses the mouse button on the edge. As in a window in front, the view under the
    /// mouse gets that event and all until the button is released.
    func pressEdge() throws -> PaneEdgeView {
        let place = try edge()
        // Other views could wait for the button to be released.
        let view = try #require(try view(at: place) as? PaneEdgeView)
        view.mouseDown(with: try mouse(.leftMouseDown, place))
        return view
    }

    /// Drags the strip's edge as far as each of these distances from where it was.
    ///
    /// - Parameter duringStep: What else happens before the window shows a step.
    func dragEdge(
        to distances: [CGFloat], _ check: () throws -> Void = {}, duringStep: () throws -> Void = {}
    ) async throws {
        let start = try edge()
        let view = try pressEdge()
        for distance in distances {
            view.mouseDragged(with: try mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y + distance)))
            try duringStep()
            await settle()
            try check()
        }
        view.mouseUp(with: try mouse(.leftMouseUp, NSPoint(x: start.x, y: start.y + (distances.last ?? 0))))
        await settle()
    }

    /// Reads the open folder again, as while it is being indexed.
    func refresh(_ change: (inout [Int64]) -> Void) throws {
        let contents = try #require(model.folderContents)
        var itemIDs = contents.snapshot.itemIDs
        change(&itemIDs)
        model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder),
            snapshot: try MediaIDSnapshot(folderID: try #require(contents.folder).id, itemIDs: itemIDs),
            loadedItems: contents.loadedItems)
        model.folderSnapshotRevision += 1
    }

    /// How far a photo is from the middle of the strip, or nil if it isn't whole in view.
    func distanceFromTheMiddle(of itemID: Int64) throws -> CGFloat? {
        let strip = try strip()
        let index = try #require(model.folderContents?.snapshot.itemIDs.firstIndex(of: itemID))
        return try isWhole(index)
            ? cellFrame(ofItem: index, in: strip).midX - strip.convert(strip.visibleRect, to: nil).midX : nil
    }

    /// Whether a menu item is there, and enabled.
    func isEnabled(_ title: String) throws -> Bool {
        let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
        menu.update()
        return try #require(menu.items.first { $0.title == title }, "\(title)").isEnabled
    }

    func edgeForVoiceOver() throws -> PaneEdgeView {
        try #require(views(PaneEdgeView.self).first { $0.accessibilityLabel() == "Filmstrip size" })
    }

    func isWhole(_ item: Int) throws -> Bool {
        let strip = try strip()
        return try strip.convert(strip.visibleRect, to: nil).contains(cellFrame(ofItem: item, in: strip))
    }

    func scrollStrip(to x: CGFloat) async throws {
        let area = try #require(try strip().enclosingScrollView)
        area.contentView.scroll(to: NSPoint(x: x, y: 0))
        area.reflectScrolledClipView(area.contentView)
        await settle()
    }
}

extension WindowTests {
    @Test(arguments: [false, true])
    func theFilmstripFollowsItsEdge(isLoupe: Bool) async throws {
        let app = try await openApp(isLoupe: isLoupe)
        defer { app.close() }
        #expect(try app.stripSide() == 72)
        let before = try app.stripFrame()
        for distance in [1.0, 7, 30, -5, 39] {
            let start = try app.stripFrame()
            let side = try app.stripSide()
            try await app.dragEdge(to: [CGFloat(distance / 2), CGFloat(distance)]) { () throws in
                #expect(try app.stripSide() == app.stripSide().rounded(), "whole points")
            }
            let after = try app.stripFrame()
            #expect(after.height == start.height + CGFloat(distance), "\(distance)")
            #expect(try app.stripSide() == side + CGFloat(distance), "\(distance)")
            #expect(after.minY == before.minY, "the lower edge stays")
            // The cells grow with it, and nothing is cut off.
            let cell = try app.cellFrame(ofItem: 2, in: app.strip())
            #expect(after.maxY - cell.maxY == 4 && cell.minY - after.minY >= 4, "\(cell) in \(after)")
        }
    }

    /// macOS counts the second one as a double-click, which does nothing here.
    @Test func aQuickSecondPressDragsTheEdgeToo() async throws {
        let app = try await openApp()
        defer { app.close() }
        let edge = try app.edge()
        let view = try app.pressEdge()
        view.mouseUp(with: try app.mouse(.leftMouseUp, edge))
        view.mouseDown(with: try app.mouse(.leftMouseDown, edge, clicks: 2))
        view.mouseDragged(with: try app.mouse(.leftMouseDragged, NSPoint(x: edge.x, y: edge.y + 20)))
        await app.settle()
        #expect(try app.stripSide() == 92)
        view.mouseUp(with: try app.mouse(.leftMouseUp, NSPoint(x: edge.x, y: edge.y + 20)))
        #expect(!app.model.filmstripSize.isDragging)
    }

    @Test func theFilmstripStopsAtItsLimits() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.dragEdge(to: [500]) { () throws in
            #expect(try app.stripSide() == 144)
            #expect(try app.edgeForVoiceOver().cursor == .rowResize(directions: .down))
        }
        #expect(try app.showsFullRow())
        try await app.dragEdge(to: [-20]) { () throws in
            #expect(try app.edgeForVoiceOver().cursor == .rowResize)
        }
        try await app.dragEdge(to: [-500]) { () throws in
            #expect(try app.stripSide() == 72)
            #expect(try app.edgeForVoiceOver().cursor == .rowResize(directions: .up))
        }
        // Beyond a limit, the way back begins only where the pointer meets the edge.
        try await app.dragEdge(to: [-60, 10])
        #expect(try app.stripSide() == 82)
    }

    @Test(arguments: [false, true], [false, true])
    func theEdgeTakesOnlyItsOwnClicks(isSmall: Bool, isLoupe: Bool) async throws {
        let app = try await openApp(size: isSmall ? HostedApp.smallest : wholeWindow, isLoupe: isLoupe)
        defer { app.close() }
        let edge = try app.edge()
        let strip = try app.stripFrame()
        // Beside the sidebar, its own edge begins.
        for x in [strip.minX + 10, strip.midX, strip.maxX - 1] {
            // The hairline is one point high.
            for y in [-3.0, 0, 3] {
                #expect(try app.isEdge(at: NSPoint(x: x, y: edge.y + y)), "\(x), \(y)")
            }
            for y in [-5.0, 4] {
                #expect(try !app.isEdge(at: NSPoint(x: x, y: edge.y + y)), "\(x), \(y)")
            }
        }
        // The first row of points of a photo's cell, and the glass of the grid's toolbar.
        let cell = try app.cellFrame(ofItem: 1, in: app.strip())
        let photo = try #require(try app.view(at: NSPoint(x: cell.midX, y: cell.maxY - 0.5)))
        #expect(photo.isDescendant(of: try app.strip()))
        for frame in try app.menus().values {
            let frame = app.window.convertFromScreen(frame)
            #expect(try !app.isEdge(at: NSPoint(x: frame.midX, y: frame.minY)))
        }
    }

    @Test(arguments: [false, true])
    func theMenuMakesTheFilmstripTallerAndShorter(isLoupe: Bool) async throws {
        let app = try await openApp(isLoupe: isLoupe)
        defer { app.close() }
        try await app.choose(taller)
        #expect(try app.stripSide() == 80)
        try await app.choose(shorter)
        #expect(try app.stripSide() == 72)
        #expect(try !app.isEnabled(shorter))
        #expect(try app.isEnabled(taller))
        for _ in 1...9 { try await app.choose(taller) }
        #expect(try app.stripSide() == 144)
        #expect(try app.isEnabled(shorter))
        #expect(try !app.isEnabled(taller))

        app.model.toggleFilmstrip()
        await app.settle()
        #expect(try !app.isEnabled(shorter), "nobody would see it")
        #expect(try !app.isEnabled(taller))
        app.model.toggleFilmstrip()
        await app.settle()
        #expect(try app.stripSide() == 144)
    }

    @Test func voiceOverAdjustsTheEdge() async throws {
        let app = try await openApp()
        defer { app.close() }
        let edge = try app.edgeForVoiceOver()
        #expect(try app.controls(["AXSplitter"]).keys.contains("Filmstrip size"))
        func value() -> String? { edge.accessibilityValueDescription() }
        #expect(edge.accessibilityValue() as? Double == 72)
        #expect(value() == "72 points")
        #expect(edge.accessibilityMinValue() as? Double == 72)
        #expect(edge.accessibilityMaxValue() as? Double == 144)

        #expect(edge.accessibilityPerformIncrement())
        await app.settle()
        #expect(try app.stripSide() == 80)
        #expect(value() == "80 points")
        #expect(edge.accessibilityPerformDecrement())
        #expect(!edge.accessibilityPerformDecrement(), "the smallest size")
        await app.settle()
        #expect(try app.stripSide() == 72)
        #expect(value() == "72 points")
    }

    @Test func theFilmstripIsAsTallAsBeforeAfterARestart() async throws {
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func open(_ size: NSSize) async throws -> HostedApp {
            let model = try PreviewFixtures.makeModel(
                using: PreviewFixtures.makeEnvironment(), loupeDefaults: defaults)
            let app = await HostedApp(model, size: size)
            try await app.showPhotos(200)
            return app
        }
        let first = try await open(wholeWindow)
        try await first.dragEdge(to: [48])
        #expect(try first.stripSide() == 120)
        first.close()

        // In between, a window that is too low for it.
        let low = try await open(HostedApp.smallest)
        #expect(try low.stripSide() < 120)
        low.close()

        let second = try await open(wholeWindow)
        #expect(try second.stripSide() == 120)
        second.close()
    }

    /// 500 points leave 137 for the strip, 32 of them for what is around the thumbnails.
    @Test func aLowWindowMakesTheFilmstripLowerForTheTimeBeing() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.dragEdge(to: [500])
        await app.resize(to: HostedApp.smallest)
        let bar = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        #expect(try app.stripSide() == 105 - bar)
        #expect(try app.showsFullRow())
        #expect(try app.isWhole(2))
        #expect(try !app.isEnabled(taller), "it couldn't be seen")
        #expect(try app.edgeForVoiceOver().accessibilityMaxValue() as? Double == Double(105 - bar))

        // Trying to make it taller, or going back to where the drag began, chooses nothing.
        try await app.dragEdge(to: [30])
        try await app.dragEdge(to: [-15, 0])
        await app.resize(to: wholeWindow)
        #expect(try app.stripSide() == 144)

        // From what can be seen there, and not from what was chosen.
        await app.resize(to: HostedApp.smallest)
        try await app.choose(shorter)
        #expect(try app.stripSide() == 97 - bar)
        await app.resize(to: wholeWindow)
        #expect(try app.stripSide() == 97 - bar)
    }

    @Test func aMessageTakesRoomFromTheFilmstripOnlyForTheTimeBeing() async throws {
        let app = try await openApp(size: NSSize(width: 960, height: 560))
        defer { app.close() }
        try await app.dragEdge(to: [500])
        #expect(try app.stripSide() == 144)
        app.model.indexingError = .failed
        await app.settle()
        let side = try app.stripSide()
        #expect(side < 144 && side >= 72)
        try await app.scrollGrid(toEnd: false)
        #expect(try app.showsFullRow())
        app.model.indexingError = nil
        await app.settle()
        #expect(try app.stripSide() == 144)
    }

    @Test func whileDraggingTheActivePhotoStaysInViewAndTheGridInPlace() async throws {
        let app = try await openApp()
        defer { app.close() }
        try app.scrollGrid(to: 1_330)
        app.model.selection = MediaSelection(10_100)
        await app.settle()
        let strip = try app.strip()
        let pitch = try app.cellFrame(ofItem: 1, in: strip).minX - app.cellFrame(ofItem: 0, in: strip).minX
        // In the middle, and cut off at either side.
        for start in [90 * pitch, 99 * pitch + 60, 99 * pitch - strip.visibleRect.width + 60] {
            try await app.scrollStrip(to: start)
            try app.scrollGrid(to: 1_330)
            await app.settle()
            let grid = try app.photosInView()
            try await app.dragEdge(to: [1, 20, 72, 30, -8, 0]) { () throws in
                #expect(try app.isWhole(99), "from \(start)")
                let now = try app.photosInView()
                #expect(now.range.lowerBound == grid.range.lowerBound && now.distance == grid.distance)
            }
        }
        // The user has scrolled away from it: the photo in the middle stays there.
        try await app.scrollStrip(to: 20 * pitch)
        func photoInTheMiddle() throws -> Int? {
            strip.indexPathForItem(at: NSPoint(x: strip.visibleRect.midX, y: strip.visibleRect.midY))?.item
        }
        try await app.scrollStrip(to: 20 * pitch + 16 + 40 - strip.visibleRect.width / 2)
        #expect(try photoInTheMiddle() == 20)
        try await app.dragEdge(to: [10, 72, -8]) { () throws in
            #expect(try photoInTheMiddle() == 20)
        }
    }

    @Test(arguments: [0, 3, 150], [Int64(10_100), nil])
    func aRefreshWhileDraggingKeepsThePlace(added: Int, activeID: Int64?) async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selection = activeID.map { MediaSelection($0) } ?? MediaSelection()
        await app.settle()
        // The active photo is near the right edge, or else photo 100 is in the middle.
        let strip = try app.strip()
        let cell = try #require(strip.layoutAttributesForItem(at: IndexPath(item: 99, section: 0))).frame
        try await app.scrollStrip(to: cell.midX - strip.visibleRect.width / 2 - (activeID == nil ? 0 : 400))
        let before = try #require(try app.distanceFromTheMiddle(of: 10_100))
        #expect(before == (activeID == nil ? 0 : 400))

        var nextID: Int64 = 20_000
        try await app.dragEdge(to: [40, 72, 10], { () throws in
            let now = try #require(try app.distanceFromTheMiddle(of: 10_100), "out of view")
            #expect(abs(now - before) <= 1)
        }, duringStep: {
            try app.refresh { itemIDs in
                itemIDs.insert(contentsOf: (0..<added).map { nextID + Int64($0) }, at: 0)
            }
            nextID += Int64(added)
        })
    }

    @Test func aRefreshWithoutThePhotoInTheMiddleKeepsTheOnesBesideIt() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.selection = MediaSelection()
        await app.settle()
        let strip = try app.strip()
        let cell = try #require(strip.layoutAttributesForItem(at: IndexPath(item: 99, section: 0))).frame
        try await app.scrollStrip(to: cell.midX - strip.visibleRect.width / 2)
        try await app.dragEdge(to: [40], duringStep: {
            try app.refresh { $0.removeAll { $0 == 10_100 } }
        })
        let distances = try [10_099, 10_101].compactMap { try app.distanceFromTheMiddle(of: $0) }
        #expect(distances.contains { abs($0) < 200 }, "\(distances)")
    }

    /// SwiftUI can update the strip again before AppKit has laid out the cells for the first.
    @Test func aStepRightAfterARefreshWithFewerPhotosIsSafe() async throws {
        let app = try await openApp()
        defer { app.close() }
        let strip = try #require(try app.strip() as? ThumbnailCollectionView)
        let coordinator = try #require(strip.coordinator)
        let contents = try #require(app.model.folderContents)
        try await app.scrollStrip(to: strip.frame.width - strip.visibleRect.width)
        let fewer = try MediaIDSnapshot(
            folderID: try #require(contents.folder).id, itemIDs: Array(contents.snapshot.itemIDs.prefix(20)))
        for side in [72.0, 80] {
            coordinator.update(
                source: contents.source, snapshot: fewer, snapshotRevision: -1,
                loadedItems: contents.loadedItems, selection: app.model.selection,
                thumbnailSize: side, accessibilityLabel: "Filmstrip")
        }
        strip.layoutSubtreeIfNeeded()
        #expect(strip.numberOfItems(inSection: 0) == 20)
        #expect(strip.layoutAttributesForItem(at: IndexPath(item: 19, section: 0))?.frame.width == 88)
    }

    /// A new active photo comes into view as always.
    @Test func aRefreshWithANewActivePhotoShowsThat() async throws {
        let app = try await openApp()
        defer { app.close() }
        try await app.scrollStrip(to: 5_000)
        try await app.dragEdge(to: [40], duringStep: {
            try app.refresh { $0.reverse() }
            app.model.selection = MediaSelection(10_150)
        })
        #expect(try app.distanceFromTheMiddle(of: 10_150).map { abs($0) <= 1 } == true)
    }

    /// Another size means reading and decoding the file again.
    @Test func theLargePhotoIsLoadedOnceAfterDragging() async throws {
        let loader = NumberedPhotoLoader()
        let app = try await openApp(isLoupe: true, loader: loader)
        defer { app.close() }
        await waitUntil { app.sharpNumber != nil }
        await app.settle()
        let before = Set(loader.decodedSizes)
        let height = try app.largePhotoFrame().height
        try await app.dragEdge(to: [10, 20, 30, 40]) { () throws in
            #expect(app.model.filmstripSize.isDragging)
        }
        #expect(try app.largePhotoFrame().height < height)
        await waitUntil { Set(loader.decodedSizes) != before }
        await app.settle()
        #expect(Set(loader.decodedSizes).subtracting(before).count == 1)
    }

    @Test func hidingTheFilmstripEndsADrag() async throws {
        let app = try await openApp()
        defer { app.close() }
        _ = try app.pressEdge()
        #expect(app.model.filmstripSize.isDragging)
        app.model.toggleFilmstrip()
        await app.settle()
        #expect(!app.model.filmstripSize.isDragging)
    }

    /// Where only the smallest size has room, there is no direction left.
    @Test func theEdgeHasThePlainArrowWhereItCannotMove() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.model.filmstripSize.largest = ThumbnailGridMetrics.minimumFilmstripSide
        #expect(try app.edgeForVoiceOver().cursor == .arrow)
    }

    /// Another window or a sheet that comes to the front gets the release of the button.
    @Test func losingTheKeyboardEndsADrag() async throws {
        let app = try await openApp()
        defer { app.close() }
        app.window.isInFront = true
        let start = try app.edge()
        let view = try app.pressEdge()
        view.mouseDragged(with: try app.mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y + 20)))
        // Another window's loss isn't this one's.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: PretendWindow())
        #expect(app.model.filmstripSize.isDragging)
        app.window.isInFront = false
        #expect(!app.model.filmstripSize.isDragging)
        view.mouseDragged(with: try app.mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y + 40)))
        await app.settle()
        #expect(try app.stripSide() == 92, "it stays as it was then")
    }

    @Test func scrollingOnTheEdgeMovesWhatIsUnderIt() async throws {
        let app = try await openApp()
        defer { app.close() }
        let edge = try app.edge()
        let strip = try #require(try app.strip().enclosingScrollView)
        let grid = try #require(try app.grid().enclosingScrollView)
        for (y, area, other) in [(-3.0, strip, grid), (3, grid, strip)] {
            let point = NSPoint(x: edge.x, y: edge.y + y)
            let before = (area.contentView.bounds.origin, other.contentView.bounds.origin)
            let view = try #require(try app.view(at: point) as? PaneEdgeView)
            view.scrollWheel(with: try app.scroll(at: point))
            await app.settle()
            #expect(area.contentView.bounds.origin != before.0, "\(y)")
            #expect(other.contentView.bounds.origin == before.1, "\(y)")
            #expect(try app.isEdge(at: point), "it still takes clicks")
        }
        // SwiftUI's view around the large photo must not send it back.
        app.model.selectItem(10_003)
        app.model.openLoupe()
        await app.settle()
        let above = NSPoint(x: edge.x, y: edge.y + 3)
        try #require(try app.view(at: above) as? PaneEdgeView).scrollWheel(with: try app.scroll(at: above))
        #expect(app.model.loupe != nil)
    }
}

@MainActor
@Test(arguments: [
    ("abc" as any Sendable, 72.0), (Double.nan, 72), (Double.infinity, 72), ([1, 2], 72),
    (-5.0, 72), (0, 72), (1e9, 144), (100.4, 100),
] as [(any Sendable, Double)])
func aSavedSizeThatMakesNoSenseGivesAValidOne(saved: any Sendable, expected: Double) throws {
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let size = FilmstripSize(defaults: defaults)
    size.largest = 144
    size.step(1)
    let key = try #require(defaults.persistentDomain(forName: name)?.keys.first)
    defaults.set(saved, forKey: key)
    #expect(FilmstripSize(defaults: defaults).chosen == expected)
}

/// So no size needs a new version of the thumbnails, which would read all photos again.
@Test func theThumbnailsHaveEnoughPixelsForTheTallestFilmstrip() {
    #expect(Double(ThumbnailSpec.current.maxPixelSize) >= 2 * ThumbnailGridMetrics.maximumFilmstripSide)
}
#endif
