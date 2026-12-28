// Scenarios: features/browsing/loupe-view.feature, "Zooming shows which part of the photo I go to"
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Loupe view with photo 1, in a window in which it is larger than the view at 100%. Its
/// zoom stands still, so a test can look at any moment of it and never waits for one.
@MainActor
private final class ZoomingApp {
    let app: HostedApp
    let loader: NumberedPhotoLoader
    private let isReduced = Motion.isReduced
    private var eventsHandedOn = 0
    private var monitor: Any?

    /// - Parameters:
    ///   - gate: Holds back the sharp photos until it is open.
    ///   - scrollBars: The same on every Mac, whatever its system settings say.
    init(
        photoSize: PixelSize = NumberedPhotoLoader.fullSize, reducesMotion: Bool = false,
        gate: AppTestGate? = nil, scrollBars: NSScroller.Style = .overlay
    ) async throws {
        loader = NumberedPhotoLoader(photoSize: photoSize)
        gate.map(loader.block)
        // The photo has the same area whether the filmstrip has a permanent scroll bar or not.
        let height = 596 + HostedApp.spaceForScrollBar(scrollBars)
        app = await HostedApp(
            try makeLoupeModel(loader), size: NSSize(width: 756, height: height), scrollBars: scrollBars)
        Motion.isReduced = { reducesMotion }
        do {
            try await open(isGated: gate != nil)
        } catch {
            // Nobody else can, because the test never gets this object.
            close()
            throw error
        }
    }

    private func open(isGated: Bool) async throws {
        app.window.isInFront = true
        try await app.showNumberedPhotos(20, size: loader.photoSize)
        for number in 1...3 {
            app.model.thumbnails[Int64(10_000 + number)] = PreviewFixtures.loadedThumbnail(seed: 1)
        }
        app.model.selectItem(10_001)
        app.model.openLoupe()
        await waitUntil { self.app.largePhoto?.layer != nil && self.app.drawnImage != nil }
        _ = try #require(app.largePhoto?.layer)
        if !isGated {
            await waitUntil { self.app.sharpNumber == 1 }
        }
        await app.settle()
        layer.speed = 0
        now = 0
        monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] event in
            self?.eventsHandedOn += 1
            return event
        }
    }

    func close() {
        monitor.map(NSEvent.removeMonitor)
        // Without one after Loupe view was closed.
        app.largePhoto?.layer?.speed = 1
        app.close()
        Motion.isReduced = isReduced
    }

    var photo: LoupePhotoView { app.largePhoto! }
    var layer: CALayer { photo.layer! }
    var scrollView: LoupeScrollView { photo.enclosingScrollView as! LoupeScrollView }
    /// What sees the next key or click. macOS alone keeps it, so a weak reference to it is
    /// nil once it was removed.
    var inputMonitor: AnyObject? { scrollView.inputMonitor as AnyObject? }

    /// Whether the photo is still on its way.
    var isMoving: Bool { layer.animationKeys()?.isEmpty == false }

    /// How many seconds ago the zoom began, if it began at 0.
    var now: TimeInterval = 0 {
        didSet {
            // Core Animation notes the beginning when it gets the zoom.
            CATransaction.flush()
            // The time of a layer without speed is what this says. 0 has another meaning
            // in Core Animation.
            layer.timeOffset = 1 + now
            CATransaction.flush()
        }
    }

    /// Where the photo is drawn in the window, so many seconds after the zoom began.
    func drawnFrame(after seconds: TimeInterval) throws -> NSRect {
        let before = now
        now = seconds
        defer { now = before }
        return scrollView.contentView.convert(try #require(layer.presentation()).frame, to: nil)
    }

    /// Expects the photo to be on its way from one frame to another at each moment. Size
    /// and place go together, so it doesn't wobble.
    func expectZoom(from start: NSRect, to end: NSRect, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for moment in moments {
            let part = Motion.easing.value(at: moment / 0.18)
            func between(_ one: CGFloat, _ other: CGFloat) -> CGFloat { one + (other - one) * part }
            let expected = NSRect(
                x: between(start.minX, end.minX), y: between(start.minY, end.minY),
                width: between(start.width, end.width), height: between(start.height, end.height))
            let drawn = try drawnFrame(after: moment)
            #expect(isClose(drawn, expected, by: 0.1), "\(moment)", sourceLocation: sourceLocation)
        }
        #expect(isClose(try drawnFrame(after: 0.181), end), sourceLocation: sourceLocation)
    }

    func zoomWithKey() async throws {
        try await app.press(.space)
    }

    /// Changes what the catalog knows about photo 1, as a rescan does.
    func rescan(size: PixelSize) async throws {
        let contents = try #require(app.model.folderContents)
        let items = try contents.items.map { item in
            guard item.id == 10_001 else { return item }
            return try MediaItem(
                id: item.id, volumeID: item.volumeID, folderID: item.folderID, kind: item.kind, path: item.path,
                metadata: .photo(PhotoMetadata(
                    captureDate: nil, width: size.width, height: size.height, orientation: .up)),
                fileSize: item.fileSize, modifiedAt: item.modifiedAt, dateAdded: item.dateAdded,
                contentFingerprint: nil)
        }
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder), snapshot: contents.snapshot, loadedItems: LoadedMediaItems(items))
        await app.settle()
    }

    /// Lets the app handle an event as if it came from macOS. The app hands it to all
    /// monitors, unless one of them keeps it, but not to a window that is never shown. So
    /// the photo gets it here.
    func send(_ event: NSEvent) {
        var count = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { event in
            count += 1
            return event
        }
        let handedOn = eventsHandedOn
        NSApplication.shared.sendEvent(event)
        monitor.map(NSEvent.removeMonitor)
        // One monitor is older than the zoom and one is newer, whichever macOS asks first.
        #expect(count == 1 && eventsHandedOn == handedOn + 1, "nothing is lost")
        switch event.type {
        case .keyDown: photo.keyDown(with: event)
        case .leftMouseDown: photo.mouseDown(with: event)
        case .leftMouseDragged: photo.mouseDragged(with: event)
        case .leftMouseUp: photo.mouseUp(with: event)
        default: break
        }
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func wheel(_ distance: Int32) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: distance, wheel2: 0, wheel3: 0))
        return try #require(NSEvent(cgEvent: event))
    }
}

private let landscape = NumberedPhotoLoader.fullSize
private let portrait = PixelSize(width: 1_201, height: 1_501)!
/// At 100% it is wider than the view, but not as high.
private let panorama = PixelSize(width: 3_001, height: 601)!

/// From the start to just before the end.
private let moments: [TimeInterval] = [0, 0.01, 0.03, 0.06, 0.09, 0.12, 0.15, 0.175]

/// What is at this point of the window, from 0 to 1 each way in the photo.
private func place(of point: NSPoint, in frame: NSRect) -> NSPoint {
    NSPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
}

private func point(_ place: NSPoint, in frame: NSRect) -> NSPoint {
    NSPoint(x: frame.minX + place.x * frame.width, y: frame.minY + place.y * frame.height)
}

private func distance(_ one: NSPoint, _ other: NSPoint) -> CGFloat {
    hypot(one.x - other.x, one.y - other.y)
}

private func isClose(_ one: NSRect, _ other: NSRect, by limit: CGFloat = 0.01) -> Bool {
    abs(one.minX - other.minX) <= limit && abs(one.minY - other.minY) <= limit
        && abs(one.width - other.width) <= limit && abs(one.height - other.height) <= limit
}

@MainActor
@Test func motionSlowsDownAndNeverGoesTooFar() {
    let values = stride(from: 0, through: 1, by: 0.05).map(Motion.easing.value)
    let steps = zip(values.dropFirst(), values).map { $0 - $1 }
    #expect(abs(values[0]) < 0.001 && abs((values.last ?? 0) - 1) < 0.001)
    #expect(steps.allSatisfy { $0 > 0 })
    #expect(zip(steps.dropFirst(), steps).allSatisfy { $0 < $1 })
    #expect(Motion.zoom == 0.18)
}

extension WindowTests {
    @Test(arguments: [landscape, portrait, panorama])
    func thePhotoGrowsAndShrinks(size: PixelSize) async throws {
        let zooming = try await ZoomingApp(photoSize: size)
        defer { zooming.close() }
        for _ in 1...2 {
            let start = try zooming.app.largePhotoFrame()
            try await zooming.zoomWithKey()
            try #require(zooming.isMoving)
            let end = try zooming.app.largePhotoFrame()
            #expect(abs(end.width - start.width) > 200)
            try zooming.expectZoom(from: start, to: end)
        }
    }

    @Test(arguments: [("Zoom In", 3), ("Zoom Out", 3)])
    func fromEachLevelToTheNextThePhotoMovesTheSameWay(title: String, steps: Int) async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        if title == "Zoom Out" {
            for _ in 1...steps { try await zooming.app.choose("Zoom In") }
        }
        for _ in 1...steps {
            let start = try zooming.app.largePhotoFrame()
            try await zooming.app.choose(title)
            try #require(zooming.isMoving)
            try zooming.expectZoom(from: start, to: try zooming.app.largePhotoFrame())
        }
    }

    /// The bars take their room from the view while the photo is larger than it.
    @Test(arguments: [landscape, portrait, panorama])
    func permanentScrollBarsDoNotMoveTheZoom(size: PixelSize) async throws {
        let zooming = try await ZoomingApp(photoSize: size, scrollBars: .legacy)
        defer { zooming.close() }
        for _ in 1...2 {
            let start = try zooming.app.largePhotoFrame()
            let area = zooming.scrollView.contentView.frame.size
            try await zooming.zoomWithKey()
            try #require(zooming.isMoving)
            try #require(zooming.scrollView.contentView.frame.size != area, "bars came or went")
            try zooming.expectZoom(from: start, to: try zooming.app.largePhotoFrame())
        }
    }

    /// macOS changes them when a mouse is connected, for example.
    @Test(arguments: [landscape, portrait, panorama])
    func otherScrollBarsDuringTheZoomChangeOnlyItsEnd(size: PixelSize) async throws {
        let zooming = try await ZoomingApp(photoSize: size)
        defer { zooming.close() }
        let start = try zooming.app.largePhotoFrame()
        try await zooming.zoomWithKey()
        zooming.now = 0.05
        let area = zooming.scrollView.contentView.frame.size
        zooming.scrollView.scrollerStyle = .legacy
        await zooming.app.settle()
        try #require(zooming.scrollView.contentView.frame.size != area, "the bars take room")
        #expect(zooming.isMoving)
        try zooming.expectZoom(from: start, to: try zooming.app.largePhotoFrame())
    }

    /// This one takes its real time.
    @Test func theZoomEndsByItself() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        weak let monitor = zooming.inputMonitor
        try #require(monitor != nil)
        // The layer's clock goes on from where it stands.
        zooming.layer.beginTime = CACurrentMediaTime()
        zooming.layer.speed = 1
        await waitUntil { !zooming.isMoving }
        #expect(isClose(try zooming.drawnFrame(after: 0), try zooming.app.largePhotoFrame()))
        // Core Animation says that it is done right after that.
        await zooming.app.settle()
        #expect(monitor == nil)
    }

    @Test(arguments: [NSPoint(x: 0.4, y: 0.6), NSPoint(x: 0.613, y: 0.457)])
    func theSpotIClickStaysUnderThePointerAllTheWay(spot: NSPoint) async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let pointer = point(spot, in: try zooming.app.largePhotoFrame())
        try await zooming.app.useMouse(from: pointer)
        try #require(zooming.isMoving)
        for moment in moments {
            let frame = try zooming.drawnFrame(after: moment)
            // Whole pixels at the end can take half a point.
            #expect(distance(point(spot, in: frame), pointer) <= 0.75, "\(moment)")
        }
    }

    @Test func nearTheEdgeTheSpotGoesStraightToItsPlace() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let spot = NSPoint(x: 0.03, y: 0.95)
        let pointer = point(spot, in: try zooming.app.largePhotoFrame())
        try await zooming.app.useMouse(from: pointer)
        try #require(zooming.isMoving)
        let end = distance(point(spot, in: try zooming.app.largePhotoFrame()), pointer)
        #expect(end > 5)
        let distances = try moments.map { distance(point(spot, in: try zooming.drawnFrame(after: $0)), pointer) }
        #expect(distances == distances.sorted(), "never back")
        #expect(distances[0] < 0.01 && distances.allSatisfy { $0 <= end + 0.01 })
    }

    @Test func withAKeyTheMiddleStays() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let area = zooming.scrollView.convert(zooming.scrollView.bounds, to: nil)
        let middle = NSPoint(x: area.midX, y: area.midY)
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        for moment in moments {
            let shown = place(of: middle, in: try zooming.drawnFrame(after: moment))
            #expect(distance(shown, NSPoint(x: 0.5, y: 0.5)) < 0.002, "\(moment)")
        }
    }

    @Test func theZoomEndsWhereItWouldBeWithoutMotionAndOnWholePixels() async throws {
        var ends: [[NSRect]] = []
        for reducesMotion in [true, false] {
            let zooming = try await ZoomingApp(reducesMotion: reducesMotion)
            defer { zooming.close() }
            var frames: [NSRect] = []
            for spot in [NSPoint(x: 0.4, y: 0.6), NSPoint(x: 0.613, y: 0.457), NSPoint(x: 0.03, y: 0.95)] {
                let pointer = point(spot, in: try zooming.app.largePhotoFrame())
                for _ in 1...2 {
                    try await zooming.app.useMouse(from: pointer)
                    #expect(zooming.isMoving == !reducesMotion)
                    frames.append(try zooming.app.largePhotoFrame())
                }
            }
            let scale = zooming.app.window.backingScaleFactor
            for frame in frames {
                for value in [frame.minX * scale, frame.minY * scale] {
                    #expect(abs(value - value.rounded()) < 0.001, "\(frame)")
                }
            }
            ends.append(frames)
        }
        #expect(ends[0] == ends[1])
    }

    // MARK: - Interruptions

    @Test func theNextKeyEndsTheZoomAndIsHandled() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        zooming.send(try zooming.app.keyEvent(.right))
        #expect(!zooming.isMoving)
        #expect(zooming.app.model.selection.activeID == 10_002)
        await waitUntil { zooming.app.sharpNumber == 2 }
        #expect(!zooming.isMoving, "the zoom stays for the next photo, without motion")
        #expect(zooming.app.model.loupeLevel == .full)
    }

    @Test func aKeyThatDoesNothingHereEndsItToo() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        weak let monitor = zooming.inputMonitor
        try #require(monitor != nil)
        zooming.send(try zooming.app.keyEvent(.returnKey))
        #expect(!zooming.isMoving)
        await zooming.app.settle()
        #expect(monitor == nil)
    }

    /// By the menu, so without a key or a click that the monitor would see.
    @Test(arguments: ["Loupe view", "window"])
    func closingEndsTheZoom(what: String) async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        // While it shrinks. Without Loupe view there is no 100%, and that ends the other way.
        try await zooming.zoomWithKey()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        weak let monitor = zooming.inputMonitor
        try #require(monitor != nil)
        // Kept, so it isn't its release that ends the zoom.
        let scrollView = zooming.scrollView
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: NSWindow())
        #expect(zooming.isMoving, "another window")
        if what == "window" {
            zooming.app.window.close()
        } else {
            try await zooming.app.choose("Grid")
            await waitUntil { scrollView.window == nil }
        }
        await zooming.app.settle()
        #expect(scrollView.photo.layer?.animationKeys()?.isEmpty != false)
        #expect(monitor == nil)
    }

    @Test func releasingTheViewEndsTheZoom() async throws {
        let isReduced = Motion.isReduced
        defer { Motion.isReduced = isReduced }
        Motion.isReduced = { false }
        let model = try makeLoupeModel(NumberedPhotoLoader())
        weak var released: LoupeScrollView?
        weak var monitor: AnyObject?
        try autoreleasepool {
            let view = LoupeScrollView(model: model)
            view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            for isZoomed in [false, true] {
                view.show(LoupePicture(
                    itemID: 1, image: nil, size: isZoomed ? CGSize(width: 800, height: 600) : CGSize(width: 400, height: 300),
                    level: isZoomed ? .full : .fit, chosenLevel: isZoomed ? .full : .fit, canZoom: true, description: ""))
            }
            released = view
            monitor = view.inputMonitor as AnyObject?
            try #require(monitor != nil)
        }
        await waitUntilMainThreadIsIdle()
        #expect(released == nil)
        #expect(monitor == nil)
    }

    @Test func theNextClickEndsTheZoomAndZoomsBackFromThere() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let fitting = try zooming.app.largePhotoFrame()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        let end = try zooming.app.largePhotoFrame()
        let pointer = NSPoint(x: fitting.midX, y: fitting.midY)
        zooming.send(try zooming.mouse(.leftMouseDown, pointer))
        #expect(!zooming.isMoving)
        #expect(try zooming.app.largePhotoFrame() == end)
        zooming.send(try zooming.mouse(.leftMouseUp, pointer))
        await zooming.app.settle()
        #expect(zooming.app.model.loupeLevel == .fit)
        #expect(zooming.isMoving)
        #expect(try zooming.app.largePhotoFrame() == fitting)
        #expect(isClose(try zooming.drawnFrame(after: 0), end))
    }

    @Test func draggingEndsTheZoomAndMovesThePhoto() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let fitting = try zooming.app.largePhotoFrame()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        let end = try zooming.app.largePhotoFrame()
        let pointer = NSPoint(x: fitting.midX, y: fitting.midY)
        zooming.send(try zooming.mouse(.leftMouseDown, pointer))
        zooming.send(try zooming.mouse(.leftMouseDragged, NSPoint(x: pointer.x + 30, y: pointer.y - 20)))
        #expect(!zooming.isMoving)
        #expect(isClose(try zooming.app.largePhotoFrame(), end.offsetBy(dx: 30, dy: -20)))
        zooming.send(try zooming.mouse(.leftMouseUp, NSPoint(x: pointer.x + 30, y: pointer.y - 20)))
        await zooming.app.settle()
        #expect(zooming.app.model.loupeLevel == .full)
    }

    /// The scrolling itself is macOS's, and a real scroll in a window that is never shown
    /// ends the test process.
    @Test func scrollingEndsTheZoom() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        zooming.send(try zooming.wheel(0))
        #expect(zooming.isMoving, "a finger only rests on the trackpad")
        zooming.send(try zooming.wheel(-30))
        #expect(!zooming.isMoving)

        // A scroll that had begun before the zoom.
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: zooming.scrollView)
        #expect(!zooming.isMoving)
    }

    @Test func resizingEndsTheZoom() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        await zooming.app.resize(to: NSSize(width: 900, height: 700))
        #expect(!zooming.isMoving)
        let area = zooming.scrollView.convert(zooming.scrollView.bounds, to: nil)
        let frame = try zooming.app.largePhotoFrame()
        #expect(area.insetBy(dx: -1, dy: -1).contains(frame))
        #expect(abs(frame.midX - area.midX) <= 1 && abs(frame.midY - area.midY) <= 1)
    }

    /// Without a key or a click, as after a label that also goes to the next photo.
    @Test func anotherPhotoIsThereAtOnce() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let model = zooming.app.model
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        model.selectItem(10_002)
        await waitUntil { zooming.photo.accessibilityLabel()?.hasPrefix("photo-2.jpg") == true }
        #expect(!zooming.isMoving)
        let full = CGFloat(NumberedPhotoLoader.fullSize.width) / zooming.app.window.backingScaleFactor
        #expect(try zooming.app.largePhotoFrame().width == full)

        // Also if it comes together with a zoom.
        model.selectItem(10_003)
        model.toggleLoupeZoom()
        await waitUntil { zooming.photo.accessibilityLabel()?.hasPrefix("photo-3.jpg") == true }
        await zooming.app.settle()
        #expect(try zooming.app.largePhotoFrame().width < full)
        #expect(!zooming.isMoving)
    }

    @Test func aPhotoThatCannotBeLoadedIsShownWholeWithoutMotion() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let app = zooming.app
        zooming.loader.fail("photo-3.jpg", with: .tooSlow)
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        app.model.selectItem(10_003)
        await waitUntil { (try? app.buttons().keys.contains("Try Again")) == true && zooming.photo.cursor == .arrow }
        #expect(!zooming.isMoving)
        zooming.loader.fail("photo-3.jpg", with: nil)
        try await app.pressButton("Try Again")
        await waitUntil { app.sharpNumber == 3 && zooming.photo.cursor == .openHand }
        #expect(!zooming.isMoving)
    }

    /// The same photo, unlike above, for example because a rescan found that it is missing.
    /// The view gets that directly here. In the app a message comes right after it, whose
    /// room is taken from the view, and that would end the zoom too.
    @Test func aPhotoThatCanNoLongerBeZoomedIsShownWholeWithoutMotion() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let fitting = try zooming.app.largePhotoFrame()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        zooming.scrollView.show(LoupePicture(
            itemID: 10_001, image: nil, size: fitting.size, level: .fit, chosenLevel: .fit, description: ""))
        #expect(!zooming.isMoving)
        #expect(try zooming.app.largePhotoFrame() == fitting)
    }

    /// The view shows nothing while the catalog's entry is read again.
    @Test func aPhotoThatIsGoneEndsTheZoom() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        zooming.scrollView.show(LoupePicture(
            itemID: 10_001, image: nil, size: .zero, level: .fit, chosenLevel: .fit, description: ""))
        #expect(!zooming.isMoving)
    }

    // MARK: - Meanwhile

    /// The whole photo has a whole number of pixels, unlike the place that was worked out
    /// before it was there.
    @Test(arguments: [portrait, panorama], PreferredScrollBars.all)
    func theWholePhotoArrivesWhileItShrinksWithoutAJump(size: PixelSize, scrollBars: NSScroller.Style) async throws {
        let zooming = try await ZoomingApp(photoSize: size, scrollBars: scrollBars)
        defer { zooming.close() }
        let app = zooming.app
        try await zooming.zoomWithKey()
        await waitUntil { app.drawnImage?.width == size.width }
        zooming.send(try zooming.app.keyEvent(.returnKey))
        // Otherwise the whole photo would still be in memory.
        await app.model.environment?.largePhotos.freeMemory()
        let gate = AppTestGate()
        defer { gate.open() }
        zooming.loader.block(with: gate)

        let start = try app.largePhotoFrame()
        let area = zooming.scrollView.convert(zooming.scrollView.bounds, to: nil)
        let pointer = NSPoint(x: area.midX + 60, y: area.midY + 20)
        let spot = place(of: pointer, in: start)
        try await app.useMouse(from: pointer)
        try #require(zooming.isMoving)
        let endBefore = try app.largePhotoFrame()
        zooming.now = 0.03
        let before = try zooming.drawnFrame(after: 0.03)

        gate.open()
        await waitUntil { app.drawnImage?.width != size.width }
        await app.settle()
        let end = try app.largePhotoFrame()
        try #require(!isClose(end, endBefore, by: 0.1), "it has another size now")
        #expect(zooming.isMoving)
        let after = try zooming.drawnFrame(after: 0.03)
        #expect(isClose(after, before, by: 0.75))
        #expect(distance(point(spot, in: after), point(spot, in: before)) < 0.75)
        #expect(distance(point(spot, in: try zooming.drawnFrame(after: 0)), pointer) < 0.01)
        try zooming.expectZoom(from: start, to: end)
    }

    @Test func aRescanThatFindsAnotherSizeChangesOnlyTheEnd() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let zooming = try await ZoomingApp(gate: gate)
        defer { zooming.close() }
        let start = try zooming.app.largePhotoFrame()
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        let endBefore = try zooming.app.largePhotoFrame()
        zooming.now = 0.03
        try await zooming.rescan(size: try #require(PixelSize(width: 2_000, height: 1_500)))
        let end = try zooming.app.largePhotoFrame()
        try #require(end.width > endBefore.width + 100)
        #expect(zooming.isMoving)
        try zooming.expectZoom(from: start, to: end)
    }

    @Test func theSharpPhotoArrivesInTheMiddleWithoutAJump() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let zooming = try await ZoomingApp(gate: gate)
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        #expect(zooming.app.drawnImage?.width == 320, "the thumbnail")
        let before = try zooming.drawnFrame(after: 0.05)
        gate.open()
        // The zoom stands still, so nothing here waits for its end.
        await waitUntil { zooming.app.drawnImage?.width == NumberedPhotoLoader.fullSize.width }
        #expect(zooming.app.sharpNumber == 1)
        await zooming.app.settle()
        #expect(zooming.isMoving)
        #expect(isClose(try zooming.drawnFrame(after: 0.05), before, by: 1))
    }

    @Test func theMotionLoadsNothingMore() async throws {
        var loaded: [[LargePhotoSize]] = []
        for reducesMotion in [true, false] {
            let zooming = try await ZoomingApp(reducesMotion: reducesMotion)
            defer { zooming.close() }
            let app = zooming.app
            // The next photo is loaded ahead.
            await waitUntil { zooming.loader.decodedSizes.count == 2 }
            for _ in 1...2 {
                try await zooming.zoomWithKey()
                #expect(zooming.isMoving == !reducesMotion)
                await waitUntil { app.drawnImage?.width == NumberedPhotoLoader.fullSize.width }
                try await zooming.zoomWithKey()
                await waitUntil { app.drawnImage?.width != NumberedPhotoLoader.fullSize.width }
            }
            loaded.append(zooming.loader.decodedSizes)
        }
        #expect(loaded[0] == loaded[1])
    }

    @Test func everythingElseIsThereBeforeTheZoomEnds() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        let app = zooming.app
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        for (value, cursor, button) in [
            ("Zoomed to 100%", NSCursor.openHand, "Zoom to Fit"), ("Zoomed to fit", .zoomIn, "Zoom to 100%"),
        ] {
            try await zooming.zoomWithKey()
            #expect(await announcements.said(in: app) == [value])
            #expect(ExposedElement(zooming.photo).value == value)
            #expect(zooming.photo.cursor == cursor)
            await waitUntil { (try? app.buttons().keys.contains(button)) == true }
            #expect(zooming.isMoving)
        }
    }

    // MARK: - Reduce Motion

    @Test func withReduceMotionThePhotoJumps() async throws {
        let zooming = try await ZoomingApp(reducesMotion: true)
        defer { zooming.close() }
        for isZoomed in [true, false] {
            try await zooming.zoomWithKey()
            #expect(zooming.app.model.loupeLevel == (isZoomed ? .full : .fit))
            #expect(!zooming.isMoving)
            #expect(isClose(try zooming.drawnFrame(after: 0), try zooming.app.largePhotoFrame()))
        }
    }

    @Test func turningOnReduceMotionEndsTheZoom() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        func changeDisplayOptions() {
            NSWorkspace.shared.notificationCenter.post(
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        }
        // Another one of them, such as Increase Contrast.
        changeDisplayOptions()
        #expect(zooming.isMoving)
        Motion.isReduced = { true }
        changeDisplayOptions()
        #expect(!zooming.isMoving)
        #expect(isClose(try zooming.drawnFrame(after: 0), try zooming.app.largePhotoFrame()))
    }
}
#endif
