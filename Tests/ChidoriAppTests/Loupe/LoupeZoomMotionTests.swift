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

    /// - Parameter gate: Holds back the sharp photos until it is open.
    init(reducesMotion: Bool = false, gate: AppTestGate? = nil) async throws {
        loader = NumberedPhotoLoader()
        Motion.isReduced = { reducesMotion }
        gate.map(loader.block)
        app = await HostedApp(try makeLoupeModel(loader), size: NSSize(width: 760, height: 600))
        app.window.isInFront = true
        try await app.showNumberedPhotos(20)
        for number in 1...3 {
            app.model.thumbnailStates[Int64(10_000 + number)] = .loaded(PreviewFixtures.thumbnailData(seed: 1))
        }
        app.model.selectItem(10_001)
        app.model.openLoupe()
        await waitUntil { self.app.largePhoto?.layer != nil && self.app.drawnImage != nil }
        if gate == nil {
            await waitUntil { self.app.sharpNumber == 1 }
        }
        await app.settle()
        // The time of a layer without speed is what this says. 0 has another meaning in
        // Core Animation.
        layer.speed = 0
        layer.timeOffset = 1
        monitor = NSEvent.addLocalMonitorForEvents(matching: .any) { [weak self] event in
            self?.eventsHandedOn += 1
            return event
        }
    }

    func close() {
        monitor.map(NSEvent.removeMonitor)
        layer.speed = 1
        app.close()
        Motion.isReduced = isReduced
    }

    var photo: LoupePhotoView { app.largePhoto! }
    var layer: CALayer { photo.layer! }
    var scrollView: NSScrollView { photo.enclosingScrollView! }

    /// Whether the photo is still on its way.
    var isMoving: Bool { layer.animationKeys()?.isEmpty == false }

    /// Where the photo is drawn in the window, so many seconds after the zoom began.
    func drawnFrame(after seconds: TimeInterval) throws -> NSRect {
        // Core Animation notes the beginning when it gets the zoom.
        CATransaction.flush()
        layer.timeOffset = 1 + seconds
        CATransaction.flush()
        defer {
            layer.timeOffset = 1
            CATransaction.flush()
        }
        return scrollView.contentView.convert(try #require(layer.presentation()).frame, to: nil)
    }

    func zoomWithKey() async throws {
        try await app.press(.space)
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
    @Test func thePhotoGrowsAndShrinks() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        for _ in 1...2 {
            let start = try zooming.app.largePhotoFrame()
            try await zooming.zoomWithKey()
            try #require(zooming.isMoving)
            let end = try zooming.app.largePhotoFrame()
            #expect(abs(end.width - start.width) > 200)
            for moment in moments {
                let part = Motion.easing.value(at: moment / 0.18)
                func between(_ one: CGFloat, _ other: CGFloat) -> CGFloat { one + (other - one) * part }
                // Size and place together, so the photo doesn't wobble.
                let expected = NSRect(
                    x: between(start.minX, end.minX), y: between(start.minY, end.minY),
                    width: between(start.width, end.width), height: between(start.height, end.height))
                #expect(isClose(try zooming.drawnFrame(after: moment), expected, by: 0.1), "\(moment)")
            }
            #expect(isClose(try zooming.drawnFrame(after: 0.181), end))
        }
    }

    /// This one takes its real time.
    @Test func theZoomEndsByItself() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        // The layer's clock goes on from where it stands.
        zooming.layer.beginTime = CACurrentMediaTime()
        zooming.layer.speed = 1
        await waitUntil { !zooming.isMoving }
        #expect(isClose(try zooming.drawnFrame(after: 0), try zooming.app.largePhotoFrame()))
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
        #expect(zooming.app.model.isLoupeZoomed)
    }

    @Test func aKeyThatDoesNothingHereEndsItToo() async throws {
        let zooming = try await ZoomingApp()
        defer { zooming.close() }
        try await zooming.zoomWithKey()
        try #require(zooming.isMoving)
        zooming.send(try zooming.app.keyEvent(.returnKey))
        #expect(!zooming.isMoving)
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
        #expect(!zooming.app.model.isLoupeZoomed)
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
        #expect(zooming.app.model.isLoupeZoomed)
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

    // MARK: - Meanwhile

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
            #expect(zooming.app.model.isLoupeZoomed == isZoomed)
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
