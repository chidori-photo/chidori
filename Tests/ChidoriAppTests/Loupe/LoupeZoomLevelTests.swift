// Scenarios: features/browsing/loupe-view.feature, "I look as closely as I want"
#if DEBUG
import AppKit
import Metal
import QuartzCore
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// On a display with two pixels per point, the whole photo is at about a quarter of its size.
private let large = PixelSize(width: 4_000, height: 3_000)!
/// Smaller than the view on a display with two pixels per point.
private let small = PixelSize(width: 400, height: 300)!

/// Loupe view with photo 1.
@MainActor
private final class LeveledApp {
    let app: HostedApp
    let loader: NumberedPhotoLoader
    let photoSize: PixelSize

    /// - Parameters:
    ///   - isTurned: Whether the camera was held upright: the file has the photo on its side.
    ///   - gate: Holds back the sharp photos until it is open.
    init(
        _ photoSize: PixelSize = large, isTurned: Bool = false, isSizeKnown: Bool = true, window: NSSize = NSSize(width: 760, height: 700),
        pixelsPerPoint: CGFloat = 2, scrollBars: NSScroller.Style = .overlay, defaults: UserDefaults? = nil,
        gate: AppTestGate? = nil
    ) async throws {
        self.photoSize = photoSize
        loader = NumberedPhotoLoader(photoSize: photoSize)
        gate.map(loader.block)
        app = await HostedApp(
            try makeLoupeModel(loader, loupeDefaults: defaults),
            size: window, scrollBars: scrollBars, pixelsPerPoint: pixelsPerPoint)
        do {
            let size = isTurned ? (photoSize.height, photoSize.width) : (photoSize.width, photoSize.height)
            try await app.showPhotos(20, metadata: .photo(PhotoMetadata(
                captureDate: nil, width: isSizeKnown ? size.0 : nil, height: isSizeKnown ? size.1 : nil,
                orientation: isTurned ? .right : .up)))
            for number in 1...3 {
                app.model.thumbnails[Int64(10_000 + number)] = PreviewFixtures.loadedThumbnail(seed: 1)
            }
            app.model.selectItem(10_001)
            app.model.openLoupe()
            await waitUntil { self.app.largePhoto?.accessibilityLabel()?.hasPrefix("photo-1.jpg") == true }
            if gate == nil { await waitUntil { self.app.sharpNumber == 1 } }
            await app.settle()
        } catch {
            // Nobody else can, because the test never gets this object.
            app.close()
            throw error
        }
    }

    func close() { app.close() }

    var area: NSRect {
        let scrollView = app.largePhoto!.enclosingScrollView!
        return scrollView.convert(scrollView.bounds, to: nil)
    }

    /// How many pixels of the display one pixel of the photo has, each way.
    func pixels() throws -> [CGFloat] {
        let frame = try app.largePhotoFrame()
        let scale = app.window.backingScaleFactor
        return [frame.width * scale / CGFloat(photoSize.width), frame.height * scale / CGFloat(photoSize.height)]
    }

    func isExactly(_ level: CGFloat) throws -> Bool { try pixels().allSatisfy { abs($0 - level) < 1e-9 } }
    func isWhole() throws -> Bool {
        let (frame, area) = (try app.largePhotoFrame(), area)
        return area.insetBy(dx: -1, dy: -1).contains(frame)
            && (abs(frame.width - area.width) <= 1 || abs(frame.height - area.height) <= 1)
    }

    /// A key as it comes from macOS: the menu gets it first, and then the photo.
    func type(_ key: String, _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) async throws {
        let codes: [String: UInt16] = ["=": 24, "-": 27, " ": 49]
        let code = try #require(codes[key])
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: isRepeat, keyCode: code))
        let menu = NSHostingMenu(rootView: GridMenuItems(model: app.model))
        menu.update()
        if !menu.performKeyEquivalent(with: event) {
            try #require(app.window.firstResponder).keyDown(with: event)
        }
        await app.settle()
    }

    /// Lets the catalog know photo 2 with so few pixels that it is larger than 50% as a whole.
    func makeSecondPhotoSmaller() async throws {
        let contents = try #require(app.model.folderContents)
        let items = try contents.items.map { item in
            guard item.id == 10_002 else { return item }
            return try MediaItem(
                id: item.id, volumeID: item.volumeID, folderID: item.folderID, kind: item.kind, path: item.path,
                metadata: .photo(PhotoMetadata(captureDate: nil, width: 1_200, height: 900, orientation: .up)),
                fileSize: item.fileSize, modifiedAt: item.modifiedAt, dateAdded: item.dateAdded, contentFingerprint: nil)
        }
        app.model.folderContents = OpenFolderContents(
            folder: try #require(contents.folder), snapshot: contents.snapshot, loadedItems: LoadedMediaItems(items))
        await app.settle()
    }

    /// What is at this point of the window, from 0 to 1 each way in the photo.
    func place(of point: NSPoint) throws -> NSPoint {
        let frame = try app.largePhotoFrame()
        return NSPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    }

    /// How far a place in the photo is from a point of the window, in points.
    func distance(from place: NSPoint, to point: NSPoint) throws -> CGFloat {
        let frame = try app.largePhotoFrame()
        return hypot(frame.minX + place.x * frame.width - point.x, frame.minY + place.y * frame.height - point.y)
    }
}

/// Wide, high and turned photos, and one that is only wider than the view.
private let shapes: [(PixelSize, Bool)] = [
    (large, false), (PixelSize(width: 3_001, height: 4_001)!, true), (PixelSize(width: 6_001, height: 1_501)!, false),
]
private let displays: [(CGFloat, NSScroller.Style)] = [(1, .overlay), (1, .legacy), (2, .overlay), (2, .legacy)]

@MainActor
private func menuItem(_ title: String, in model: AppModel) throws -> NSMenuItem {
    let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
    menu.update()
    return try #require(menu.items.first { $0.title == title }, "\(title)")
}

extension WindowTests {
    // MARK: - Steps

    @Test(arguments: [1, 2] as [CGFloat], ["keys", "keys with Command", "menu"])
    func iGoThroughTheLevels(pixelsPerPoint: CGFloat, how: String) async throws {
        let zooming = try await LeveledApp(pixelsPerPoint: pixelsPerPoint)
        defer { zooming.close() }
        let fitting = try zooming.app.largePhotoFrame()
        func step(_ isLarger: Bool) async throws {
            switch how {
            case "menu": try await zooming.app.choose(isLarger ? "Zoom In" : "Zoom Out")
            case "keys": try await zooming.type(isLarger ? "=" : "-")
            default: try await zooming.type(isLarger ? "=" : "-", .command)
            }
        }
        for level in [0.5, 1, 2, 4] as [CGFloat] {
            try await step(true)
            #expect(try zooming.isExactly(level), "\(level)")
        }
        #expect(try !menuItem("Zoom In", in: zooming.app.model).isEnabled)
        try await zooming.type("=")
        #expect(try zooming.isExactly(4), "there is nothing larger")
        for level in [2, 1, 0.5] as [CGFloat] {
            try await step(false)
            #expect(try zooming.isExactly(level), "\(level)")
        }
        try await step(false)
        await waitUntil { (try? zooming.app.largePhotoFrame().width) == fitting.width }
        #expect(try zooming.app.largePhotoFrame() == fitting)
        #expect(try !menuItem("Zoom Out", in: zooming.app.model).isEnabled)
        try await zooming.type("-")
        #expect(try zooming.app.largePhotoFrame() == fitting)
    }

    @Test func aSmallPhotoGoesFrom100PercentToTheWindowAndOn() async throws {
        let zooming = try await LeveledApp(small)
        defer { zooming.close() }
        #expect(try zooming.isWhole())
        try await zooming.type("-")
        #expect(try zooming.isExactly(1), "smaller")
        try await zooming.type("=")
        #expect(try zooming.isWhole())
        // 200% is smaller than the window.
        try await zooming.type("=")
        #expect(try zooming.isExactly(4))

        try await zooming.app.choose("Zoom to Fit")
        try await zooming.app.choose("Enlarge Small Photos")
        #expect(try zooming.isExactly(1))
        #expect(zooming.app.largePhoto?.cursor == .zoomIn)
        try await zooming.type("-")
        #expect(try zooming.isExactly(1), "there is nothing smaller")
        try await zooming.type("=")
        #expect(try zooming.isExactly(2))
    }

    /// The setting takes the level from the photo, but I didn't zoom.
    @Test func enlargingSmallPhotosAtALevelThatTheyThenLackHasNoMotion() async throws {
        let isReduced = Motion.isReduced
        defer { Motion.isReduced = isReduced }
        Motion.isReduced = { false }
        let zooming = try await LeveledApp(small)
        defer { zooming.close() }
        try await zooming.app.choose("Enlarge Small Photos")
        let layer = try #require(zooming.app.largePhoto?.layer)
        // Any motion stands still and is there to be found.
        layer.speed = 0
        defer { layer.speed = 1 }
        try await zooming.type("=")
        try #require(try zooming.isExactly(2))
        #expect(layer.animationKeys()?.isEmpty == false, "my own zooming")
        layer.removeAllAnimations()
        try await zooming.app.choose("Enlarge Small Photos")
        #expect(try zooming.isWhole())
        #expect(layer.animationKeys()?.isEmpty != false)
    }

    @Test func spaceZAndAClickGoToTheLevelUsedLast() async throws {
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zooming = try await LeveledApp(defaults: defaults)
        defer { zooming.close() }
        try await zooming.type(" ")
        #expect(try zooming.isExactly(1), "at first")
        try await zooming.type("=")
        let middle = NSPoint(x: zooming.area.midX, y: zooming.area.midY)
        for how in ["Space", "click", "menu"] {
            for level in [0, 2] as [CGFloat] {
                switch how {
                case "Space": try await zooming.type(" ")
                case "click": try await zooming.app.useMouse(from: middle)
                default: try await zooming.app.choose(level == 0 ? "Zoom to Fit" : "Zoom to 200%")
                }
                let isRight = try level == 0 ? zooming.isWhole() : zooming.isExactly(level)
                #expect(isRight, "\(how)")
            }
        }
        await waitUntil { (try? zooming.app.buttons().keys.contains("Zoom to Fit")) == true }
        try await zooming.type(" ")
        await waitUntil { (try? zooming.app.buttons().keys.contains("Zoom to 200%")) == true }

        // Opened again.
        let later = try await LeveledApp(defaults: defaults)
        defer { later.close() }
        #expect(try later.isWhole())
        try await later.type(" ")
        #expect(try later.isExactly(2))
        try await later.type("-")
        try await later.type("-")
        try await later.type("-")
        #expect(try later.isWhole())
        try await later.type(" ")
        #expect(try later.isExactly(0.5))
    }

    @Test func holdingSpaceGoesToTheLevelUsedLastOnce() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        for _ in 1...3 { try await zooming.type("=") }
        try await zooming.type(" ")
        for isRepeat in [false, true, true] {
            try await zooming.type(" ", isRepeat: isRepeat)
            #expect(try zooming.isExactly(2))
        }
    }

    // MARK: - Keys elsewhere

    @Test func inTheGridTheKeysStillChangeTheThumbnails() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        let model = zooming.app.model
        let size = model.thumbnailSize
        try await zooming.type("=")
        try await zooming.type("=", .command)
        #expect(try zooming.isExactly(1))
        #expect(model.thumbnailSize == size)
        #expect(try menuItem("Zoom In", in: model).keyEquivalent == "=")
        #expect(try menuItem("Larger Thumbnails", in: model).keyEquivalent.isEmpty)

        try await zooming.app.press(.escape)
        await waitUntil { zooming.app.largePhoto == nil }
        await zooming.app.settle()
        #expect(try !menuItem("Zoom In", in: model).isEnabled)
        #expect(try !menuItem("Zoom Out", in: model).isEnabled)
        #expect(try menuItem("Zoom In", in: model).keyEquivalent.isEmpty)
        #expect(try menuItem("Larger Thumbnails", in: model).keyEquivalent == "=")
        let columns = model.gridRow.columns
        let step = model.canStepThumbnailSize(1) ? 1 : -1
        let (there, back) = step == 1 ? ("=", "-") : ("-", "=")
        try await zooming.type(there)
        #expect(model.gridRow.columns == columns - step)
        try await zooming.type(back, .command)
        #expect(model.gridRow.columns == columns)
    }

    @Test(arguments: ["clip.mkv", "missing.jpg"])
    func withoutALargePhotoThereAreNoLevels(name: String) async throws {
        let app = await HostedApp(PreviewFixtures.makeModel())
        defer { app.close() }
        try await app.select(name)
        app.model.openLoupe()
        await waitUntil { app.largePhoto?.accessibilityLabel()?.hasPrefix(name) == true }
        #expect(try !menuItem("Zoom In", in: app.model).isEnabled)
        #expect(try !menuItem("Zoom Out", in: app.model).isEnabled)
        let loupe = app.model.loupe
        for characters in ["=", "-"] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: app.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: characters == "=" ? 24 : 27))
            app.largePhoto?.keyDown(with: event)
        }
        #expect(app.model.loupe == loupe)
    }

    // MARK: - Places

    @Test(arguments: shapes, displays)
    func theSpotIClickStaysUnderThePointerAtEachLevel(
        shape: (size: PixelSize, isTurned: Bool), display: (scale: CGFloat, scrollBars: NSScroller.Style)
    ) async throws {
        let zooming = try await LeveledApp(
            shape.size, isTurned: shape.isTurned, pixelsPerPoint: display.scale, scrollBars: display.scrollBars)
        defer { zooming.close() }
        let fitting = try zooming.app.largePhotoFrame()
        let pointer = NSPoint(x: fitting.minX + fitting.width * 0.55, y: fitting.minY + fitting.height * 0.45)
        let spot = try zooming.place(of: pointer)
        // Makes it the one used last.
        try await zooming.type("=")
        for level in [0.5, 1, 2, 4] as [CGFloat] {
            if level > 0.5 {
                try await zooming.type("=")
            }
            try #require(try zooming.isExactly(level))
            try await zooming.type(" ")
            await waitUntil { (try? zooming.app.largePhotoFrame()) == fitting }
            try await zooming.app.useMouse(from: pointer)
            try #require(try zooming.isExactly(level))
            // A photo that isn't as high as the view stays in the middle of that.
            let isHigher = try zooming.app.largePhotoFrame().height > zooming.area.height
            let moved = try zooming.distance(from: spot, to: pointer)
            if isHigher { #expect(moved <= 0.75, "\(level)") }
            let frame = try zooming.app.largePhotoFrame()
            #expect(abs(frame.minX + spot.x * frame.width - pointer.x) <= 0.5, "\(level)")
        }
    }

    @Test(arguments: displays)
    func withKeysTheMiddleStaysAndTheEdgeIsNeverPassed(
        display: (scale: CGFloat, scrollBars: NSScroller.Style)
    ) async throws {
        let zooming = try await LeveledApp(pixelsPerPoint: display.scale, scrollBars: display.scrollBars)
        defer { zooming.close() }
        try await zooming.type("=")
        try await zooming.type("=")
        /// What isn't under a permanent scroll bar.
        func visible() throws -> NSRect {
            let clip = try #require(zooming.app.largePhoto?.superview)
            return clip.convert(clip.bounds, to: nil)
        }
        let middle = NSPoint(x: try visible().midX, y: try visible().midY)
        // Away from the middle of the photo.
        try await zooming.app.useMouse(from: middle, to: NSPoint(x: middle.x - 90, y: middle.y + 70))
        for key in ["=", "=", "-", "-"] {
            // Each step can round to whole pixels, which the next one makes larger or smaller.
            let place = try zooming.place(of: middle)
            try await zooming.type(key)
            #expect(try zooming.distance(from: place, to: middle) <= 0.75, "\(key)")
        }
        // In the corner, nothing beside the photo comes into view.
        try await zooming.app.useMouse(from: middle, to: NSPoint(x: middle.x + 9_000, y: middle.y - 9_000))
        for key in ["=", "=", "-", "-", "-"] {
            try await zooming.type(key)
            let frame = try zooming.app.largePhotoFrame()
            #expect(frame.insetBy(dx: -0.6, dy: -0.6).contains(try visible()), "\(key)")
        }
    }

    @Test func theFilmstripAndTheWindowChangeNeitherTheLevelNorTheSpot() async throws {
        let zooming = try await LeveledApp(window: NSSize(width: 960, height: 700))
        defer { zooming.close() }
        for _ in 1...3 { try await zooming.type("=") }
        for change in ["filmstrip hidden", "smaller", "filmstrip shown", "larger"] {
            switch change {
            case "smaller": await zooming.app.resize(to: NSSize(width: 960, height: 600))
            case "larger": await zooming.app.resize(to: NSSize(width: 1_200, height: 800))
            default: zooming.app.model.toggleFilmstrip()
            }
            await zooming.app.settle()
            #expect(try zooming.isExactly(2), "\(change)")
            try await zooming.type(" ")
            #expect(try zooming.isWhole(), "\(change)")
            let fitting = try zooming.app.largePhotoFrame()
            let pointer = NSPoint(x: fitting.minX + fitting.width * 0.4, y: fitting.minY + fitting.height * 0.6)
            let spot = try zooming.place(of: pointer)
            try await zooming.app.useMouse(from: pointer)
            #expect(try zooming.isExactly(2), "\(change)")
            #expect(try zooming.distance(from: spot, to: pointer) <= 0.75, "\(change)")
        }
    }

    /// While the whole photo is larger than 50%, that would show less than the window can.
    @Test func inALargeWindowALevelCanBeSmallerThanTheWholePhoto() async throws {
        let isReduced = Motion.isReduced
        defer { Motion.isReduced = isReduced }
        Motion.isReduced = { false }
        let photo = try #require(PixelSize(width: 3_200, height: 2_400))
        let zooming = try await LeveledApp(photo, window: NSSize(width: 800, height: 700))
        defer { zooming.close() }
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        await waitUntil { zooming.app.drawnImage?.width == photo.width }
        let layer = try #require(zooming.app.largePhoto?.layer)
        layer.removeAllAnimations()
        // From here on, any motion stands still and is there to be found.
        layer.speed = 0
        defer { layer.speed = 1 }
        let reads = zooming.loader.reads
        let area = try #require(zooming.app.largePhoto?.enclosingScrollView)
        area.viewWillStartLiveResize()
        await zooming.app.resize(to: NSSize(width: 1_500, height: 1_200))
        #expect(try zooming.isWhole())
        #expect(try zooming.pixels()[0] > 0.6)
        #expect(layer.animationKeys()?.isEmpty != false, "only my own zooming moves it")
        #expect(zooming.loader.reads == reads, "not before I let go")
        await zooming.app.resize(to: NSSize(width: 800, height: 700))
        #expect(try zooming.isExactly(0.5), "the level is still the one that I chose")
        #expect(layer.animationKeys()?.isEmpty != false)
        area.viewDidEndLiveResize()
        await zooming.app.settle()
        #expect(zooming.loader.reads == reads)

        // Another photo that is shown whole there needs only the pixels that the window has.
        await zooming.app.resize(to: NSSize(width: 1_500, height: 1_200))
        func decodings() -> Int { zooming.loader.decodedSizes.filter { $0 == .full }.count }
        let before = decodings()
        try await zooming.app.press(.right)
        await waitUntil { zooming.app.sharpNumber == 2 && zooming.loader.reads.contains("photo-3.jpg") }
        #expect(try zooming.isWhole())
        #expect(decodings() == before)
        try await zooming.type("=")
        #expect(try zooming.isExactly(1), "from what I see, not from the 50% that I chose")
    }

    @Test func aPhotoWhoseSizeTheCatalogDoesNotKnowHasItsLevelsOnceItIsLoaded() async throws {
        let zooming = try await LeveledApp(small, isSizeKnown: false)
        defer { zooming.close() }
        #expect(try zooming.isWhole())
        try await zooming.type("-")
        #expect(try zooming.isExactly(1))
        try await zooming.type("=")
        try await zooming.type("=")
        #expect(try zooming.isExactly(4))
    }

    @Test func theNextPhotoHasTheSameLevelIfItCan() async throws {
        // The sharp photos never arrive, so each has the size that the catalog knows.
        let gate = AppTestGate()
        defer { gate.open() }
        let zooming = try await LeveledApp(gate: gate)
        defer { zooming.close() }
        try await zooming.makeSecondPhotoSmaller()
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        try await zooming.app.press(.right)
        #expect(try zooming.isWhole(), "it is larger than at 50%")
        #expect(ExposedElement(try #require(zooming.app.largePhoto)).value == "Zoomed to fit")
        try await zooming.app.press(.right)
        #expect(try zooming.isExactly(0.5))
        #expect(ExposedElement(try #require(zooming.app.largePhoto)).value == "Zoomed to 50%")
    }

    /// Photo 2 has no 50%, so Space shows 100% there, which I didn't choose.
    @Test func aPhotoWithoutTheLevelDoesNotChangeWhichOneIUsedLast() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let name = "chidori-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let zooming = try await LeveledApp(defaults: defaults, gate: gate)
        defer { zooming.close() }
        try await zooming.makeSecondPhotoSmaller()
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        try await zooming.type(" ")
        try await zooming.app.press(.right)
        try await zooming.type(" ")
        #expect(ExposedElement(try #require(zooming.app.largePhoto)).value == "Zoomed to 100%")
        try await zooming.type(" ")
        try await zooming.app.press(.left)
        try await zooming.type(" ")
        #expect(try zooming.isExactly(0.5))

        // Also when chidori is opened again after that.
        try await zooming.app.press(.right)
        try await zooming.type(" ")
        #expect(ExposedElement(try #require(zooming.app.largePhoto)).value == "Zoomed to 100%")
        let later = try await LeveledApp(defaults: defaults)
        defer { later.close() }
        try await later.type(" ")
        #expect(try later.isExactly(0.5))

        // A step chooses, there too.
        try await zooming.type("=")
        try await zooming.type("-")
        #expect(ExposedElement(try #require(zooming.app.largePhoto)).value == "Zoomed to 100%")
        try await zooming.type(" ")
        try await zooming.app.press(.left)
        try await zooming.type(" ")
        #expect(try zooming.isExactly(1))
    }

    // MARK: - What is loaded and drawn

    @Test func allLevelsShareOnePhotoInMemory() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        func decodings() -> Int { zooming.loader.decodedSizes.filter { $0 == .full }.count }
        // The next photo is loaded ahead.
        await waitUntil { zooming.loader.reads == ["photo-1.jpg", "photo-2.jpg"] }
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        for key in ["=", "=", "=", "-", "-", " ", " ", "-", "-", "="] {
            try await zooming.type(key)
            await waitUntil { (zooming.app.drawnImage?.width == large.width) == ((try? zooming.isWhole()) == false) }
        }
        #expect(try zooming.isExactly(0.5))
        #expect(decodings() == 1)
        #expect(zooming.loader.reads == ["photo-1.jpg", "photo-2.jpg", "photo-1.jpg"])
    }

    @Test func onlyThePixelsOfThePhotoAreCrisp() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let zooming = try await LeveledApp(gate: gate)
        defer { zooming.close() }
        func filter() -> CALayerContentsFilter? { zooming.app.largePhoto?.layer?.magnificationFilter }
        for _ in 1...3 { try await zooming.type("=") }
        try #require(try zooming.isExactly(2))
        #expect(filter() == .linear, "the thumbnail has other pixels")
        gate.open()
        await waitUntil { zooming.app.drawnImage?.width == large.width }
        #expect(filter() == .nearest)
        try await zooming.type("=")
        #expect(filter() == .nearest)
        try await zooming.type("-")
        try await zooming.type("-")
        #expect(filter() == .linear)
    }

    @Test func aSmallPhotoThatFillsTheWindowIsSmooth() async throws {
        let zooming = try await LeveledApp(small)
        defer { zooming.close() }
        #expect(try zooming.isWhole())
        #expect(zooming.app.largePhoto?.layer?.magnificationFilter == .linear)
        try await zooming.type("=")
        #expect(zooming.app.largePhoto?.layer?.magnificationFilter == .nearest)
    }

    /// The pixels as the graphics hardware draws them, which works without a display.
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs graphics hardware"))
    func eachPixelIsDrawnAsASquare() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        let photo = try #require(zooming.app.largePhoto)
        for _ in 1...3 { try await zooming.type("=") }
        try #require(try zooming.isExactly(2))
        await waitUntil { zooming.app.drawnImage?.width == large.width }
        // The photo itself has one color. This one goes the same way, with one point per pixel.
        let layer = CALayer()
        layer.contents = checkerboard(8)
        layer.magnificationFilter = try #require(photo.layer).magnificationFilter
        layer.frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        let pixels = try draw(layer, side: 16)
        for y in 0..<16 {
            for x in 0..<16 {
                let isBlack = (x / 2 + y / 2).isMultiple(of: 2)
                #expect(pixels[y * 16 + x] == (isBlack ? pixels[0] : 255 - pixels[0]), "\(x), \(y)")
            }
        }
        #expect(pixels[0] == 0 || pixels[0] == 255)
    }

    /// Between two pixels, the photo would be blurred, and flicker below 100%.
    @Test(arguments: [1, 2] as [CGFloat])
    func aPhotoIMoveStaysOnWholePixels(pixelsPerPoint: CGFloat) async throws {
        let zooming = try await LeveledApp(pixelsPerPoint: pixelsPerPoint)
        defer { zooming.close() }
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        let start = NSPoint(x: zooming.area.midX, y: zooming.area.midY)
        for distance in [10.3, 17.8, 5.2] {
            try await zooming.app.useMouse(from: start, to: NSPoint(x: start.x - distance, y: start.y + distance))
            let clip = try #require(zooming.app.largePhoto?.superview)
            for value in [clip.bounds.minX * pixelsPerPoint, clip.bounds.minY * pixelsPerPoint] {
                #expect(abs(value - value.rounded()) < 0.001, "\(value)")
            }
        }
    }

    /// Steps that are shorter than a pixel add up.
    @Test(arguments: [1, 2] as [CGFloat], ["drag", "wheel"])
    func howeverSlowlyIMoveThePhotoItGoesExactlyAsFar(pixelsPerPoint: CGFloat, how: String) async throws {
        let zooming = try await LeveledApp(pixelsPerPoint: pixelsPerPoint)
        defer { zooming.close() }
        for _ in 1...2 { try await zooming.type("=") }
        try #require(try zooming.isExactly(1))
        let app = zooming.app
        let middle = NSPoint(x: zooming.area.midX, y: zooming.area.midY)
        // The place at the start and each one after it are rounded.
        let pixel = 1 / pixelsPerPoint + 0.01
        for step in [0.2, 0.4, 0.6, -0.2, -0.4, -0.6] as [CGFloat] {
            let start = try app.largePhotoFrame()
            // 60 steps away, and 60 back.
            let ways = ((0...60) + (0..<60).reversed()).map { NSPoint(x: CGFloat($0) * step, y: CGFloat($0) * step * -0.5) }
            func check(_ number: Int) throws {
                // Less is a click with a hand that shakes.
                guard how == "wheel" || hypot(ways[number].x, ways[number].y) > 3.1 || number > 60 else { return }
                let frame = try app.largePhotoFrame()
                let isThere = abs(frame.minX - start.minX - ways[number].x) <= pixel
                    && abs(frame.minY - start.minY - ways[number].y) <= pixel
                #expect(isThere, "\(step), \(number): \(frame.minX - start.minX), \(frame.minY - start.minY)")
            }
            if how == "drag" {
                try await app.drag(along: ways.map { NSPoint(x: middle.x + $0.x, y: middle.y + $0.y) }) { try check($0) }
            } else {
                for number in 1..<ways.count {
                    // One after the other, because macOS leaves out the shorter one of the two.
                    try app.turnWheel(x: ways[number].x - ways[number - 1].x, y: 0)
                    try app.turnWheel(x: 0, y: ways[number].y - ways[number - 1].y)
                    try check(number)
                }
                await app.settle()
            }
            #expect(try app.largePhotoFrame() == start, "\(step)")
        }
    }

    /// The photo has a pixel of the display only half where it ends, right and below.
    @Test(arguments: [1, 2] as [CGFloat])
    func atTheEdgesNothingBesideThePhotoComesIntoView(pixelsPerPoint: CGFloat) async throws {
        let zooming = try await LeveledApp(PixelSize(width: 4_001, height: 3_001)!, pixelsPerPoint: pixelsPerPoint)
        defer { zooming.close() }
        try await zooming.type("=")
        try #require(try zooming.isExactly(0.5))
        let app = zooming.app, area = zooming.area
        let middle = NSPoint(x: area.midX, y: area.midY)
        for (x, y) in [(1, -1), (-1, 1)] as [(CGFloat, CGFloat)] {
            func gap() throws -> [CGFloat] {
                let frame = try app.largePhotoFrame()
                return x > 0 ? [area.minX - frame.minX, frame.maxY - area.maxY] : [frame.maxX - area.maxX, area.minY - frame.minY]
            }
            /// Whether both edges of the photo are so far from those of the view, or outside of it.
            func isGap(_ limits: ClosedRange<CGFloat>) throws -> Bool { try gap().allSatisfy(limits.contains) }
            let outside = -0.001...CGFloat.infinity
            // Up to 20 points before the corner, and then slowly into it and on.
            try await app.useMouse(from: middle, to: NSPoint(x: middle.x + x * 9_000, y: middle.y + y * 9_000))
            #expect(try isGap(-0.001...0.999 / pixelsPerPoint))
            let corner = try app.largePhotoFrame()
            try await app.useMouse(from: middle, to: NSPoint(x: middle.x - x * 20, y: middle.y - y * 20))
            for _ in 1...60 {
                try app.turnWheel(x: x * 0.4, y: y * 0.4)
                #expect(try isGap(outside))
            }
            #expect(try app.largePhotoFrame() == corner)
            // The wheel turns back at once. What went beyond the edge is not remembered.
            for _ in 1...50 { try app.turnWheel(x: -x * 0.4, y: -y * 0.4) }
            #expect(try isGap(19...21))

            // The hand holds the same spot when it comes back from beyond the edge.
            let start = try app.largePhotoFrame()
            let ways = ((0...80) + (0..<80).reversed()).map { CGFloat($0) * 0.4 }
            try await app.drag(along: ways.map { NSPoint(x: middle.x + x * $0, y: middle.y + y * $0) }) { number in
                let frame = try app.largePhotoFrame(), isOutside = try isGap(outside)
                #expect(isOutside, "\(number)")
                #expect(number != 80 || frame == corner)
            }
            #expect(try app.largePhotoFrame() == start)
        }
    }

    /// The other hand can use the keys, or the wheel.
    @Test func aZoomWhileIDragKeepsTheMiddleAndIDragOnFromThere() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        for _ in 1...2 { try await zooming.type("=") }
        let app = zooming.app
        let middle = NSPoint(x: zooming.area.midX, y: zooming.area.midY)
        let way = [0, 40, 41, 42].map { NSPoint(x: middle.x + $0, y: middle.y) }
        var before = NSRect.zero
        try await app.drag(along: way) { number in
            if number == 1 {
                try await zooming.type("=")
                before = try app.largePhotoFrame()
            }
            let frame = try app.largePhotoFrame()
            #expect(frame == before.offsetBy(dx: CGFloat(number) - 1, dy: 0))
        }
    }

    // MARK: - VoiceOver

    @Test func voiceOverSaysTheLevel() async throws {
        let zooming = try await LeveledApp()
        defer { zooming.close() }
        let photo = try #require(zooming.app.largePhoto)
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: zooming.app)
        for (key, value) in [
            ("=", "Zoomed to 50%"), ("=", "Zoomed to 100%"), ("=", "Zoomed to 200%"), ("=", "Zoomed to 400%"),
            (" ", "Zoomed to fit"), (" ", "Zoomed to 400%"), ("-", "Zoomed to 200%"),
        ] {
            try await zooming.type(key)
            #expect(await announcements.said(in: zooming.app) == [value])
            #expect(ExposedElement(photo).value == value)
        }
        try await zooming.type("=")
        _ = await announcements.said(in: zooming.app)
        try await zooming.type("=")
        #expect(await announcements.said(in: zooming.app) == [], "nothing changed")
    }
}

/// Black and white by turns.
private func checkerboard(_ side: Int) -> CGImage? {
    let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    for y in 0..<side {
        for x in 0..<side {
            context?.setFillColor(gray: (x + y).isMultiple(of: 2) ? 0 : 1, alpha: 1)
            context?.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return context?.makeImage()
}

/// Lets Core Animation draw a layer into memory, and returns the blue of each pixel.
@MainActor
private func draw(_ layer: CALayer, side: Int) throws -> [UInt8] {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let description = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    description.usage = [.renderTarget, .shaderRead]
    description.storageMode = .shared
    let texture = try #require(device.makeTexture(descriptor: description))
    // With this queue, a later command tells when the drawing is done.
    let queue = try #require(device.makeCommandQueue())
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
    renderer.layer = layer
    renderer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    CATransaction.flush()
    renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
    renderer.addUpdate(renderer.bounds)
    renderer.render()
    renderer.endFrame()
    let commands = try #require(queue.makeCommandBuffer())
    commands.commit()
    // A few microseconds for so small a picture.
    commands.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    texture.getBytes(
        &bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    return stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }
}
#endif
