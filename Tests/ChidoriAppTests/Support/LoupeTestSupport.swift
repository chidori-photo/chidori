#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Photos in memory, with 1,600 by 1,200 pixels unless a test asks for others. All bytes of one are the number in its
/// name, so a test can tell which photo is drawn. Reads can fail, or wait for a gate.
final class NumberedPhotoLoader: LargePhotoLoader, @unchecked Sendable {
    static let fullSize = PixelSize(width: 1_600, height: 1_200)!

    let photoSize: PixelSize
    private let lock = NSLock()
    private var readNames: [String] = []
    private var sizes: [LargePhotoSize] = []
    private var errors: [String: LargePhotoError] = [:]
    private var gate: AppTestGate?

    init(photoSize: PixelSize = NumberedPhotoLoader.fullSize) {
        self.photoSize = photoSize
    }

    var reads: [String] { lock.withLock { readNames } }
    var decodedSizes: [LargePhotoSize] { lock.withLock { sizes } }

    /// Nil lets the reads that begin from now on go through.
    func block(with gate: AppTestGate?) {
        lock.withLock { self.gate = gate }
    }

    func fail(_ name: String, with error: LargePhotoError?) {
        lock.withLock { errors[name] = error }
    }

    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        let name = String(path.split(separator: "/").last ?? "")
        let (error, gate) = lock.withLock {
            readNames.append(name)
            return (errors[name], self.gate)
        }
        gate?.blockUntilOpen()
        if let error {
            throw error
        }
        return ReadPicture(
            data: Data([UInt8(truncatingIfNeeded: Int(name.filter(\.isNumber)) ?? 0)]), file: nil)
    }

    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        lock.withLock { sizes.append(size) }
        let full = photoSize
        var decoded = full
        if case .fit(let box) = size {
            let scale = min(1, Double(box.width) / Double(full.width), Double(box.height) / Double(full.height))
            decoded = PixelSize(
                width: Int((Double(full.width) * scale).rounded()),
                height: Int((Double(full.height) * scale).rounded())
            ) ?? full
        }
        let pixels = Data(repeating: file.first ?? 0, count: decoded.width * decoded.height * LargePhoto.bytesPerPixel)
        guard let photo = LargePhoto(size: decoded, fullSize: full, pixels: pixels) else {
            throw .damaged
        }
        return photo
    }
}

private struct ConnectedVolume: VolumeConnection {
    func currentMount(of volume: Volume) -> VolumeMount? {
        VolumeMount(path: "/Volumes/Preview", sessionID: 1)
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
}

/// The made-up library, with large photos from this loader.
@MainActor
func makeLoupeModel(
    _ loader: NumberedPhotoLoader, performer: any MediaItemActionPerforming = FakeMediaItemActionPerformer(),
    loupeDefaults: UserDefaults? = nil
) throws -> AppModel {
    var environment = try PreviewFixtures.makeEnvironment()
    environment.largePhotos = LargePhotos(
        store: environment.catalogStore, connectionCheckCatalog: environment.catalogStore,
        connection: ConnectedVolume(), loader: loader,
        reader: NASReader(maxReads: 1), randomSeed: 1
    )
    environment.mediaItemActionPerformer = performer
    return try PreviewFixtures.makeModel(using: environment, loupeDefaults: loupeDefaults)
}

@MainActor
extension HostedApp {
    /// The large photo, or nil while the grid is shown.
    var largePhoto: LoupePhotoView? { views(LoupePhotoView.self).first }

    /// The picture in the large view, a thumbnail or the photo.
    var drawnImage: CGImage? {
        // A window off the screen draws only when it is asked to.
        largePhoto?.displayIfNeeded()
        return largePhoto?.drawnImage
    }

    /// The number of the sharp photo that is drawn. Nil for a thumbnail, which is smaller.
    var sharpNumber: Int? {
        guard let image = drawnImage, image.width > 320, let data = image.dataProvider?.data as Data? else {
            return nil
        }
        return data.first.map(Int.init)
    }

    /// Where the large photo is in the window.
    func largePhotoFrame() throws -> NSRect {
        let photo = try #require(largePhoto)
        return photo.convert(photo.bounds, to: nil)
    }

    /// Fills the folder with photos that have thumbnails and the size of `NumberedPhotoLoader`.
    func showNumberedPhotos(_ count: Int, size: PixelSize = NumberedPhotoLoader.fullSize) async throws {
        try await showNumberedPhotos(1...count, size: size)
    }

    /// The same with these numbers, in this order (`showPhotos(numbers:)`).
    func showNumberedPhotos(
        _ numbers: some Collection<Int>, size: PixelSize = NumberedPhotoLoader.fullSize
    ) async throws {
        try await showPhotos(numbers: numbers, metadata: .photo(PhotoMetadata(
            captureDate: 1_700_000_000_000, width: size.width, height: size.height, orientation: .up)))
    }

    /// Chooses an item that chidori adds to the View or the Edit menu.
    func choose(_ title: String) async throws {
        let menus = [
            NSHostingMenu(rootView: AnyView(GridMenuItems(model: model))),
            NSHostingMenu(rootView: AnyView(PanelSizeMenuItems(model: model))),
            NSHostingMenu(rootView: AnyView(SelectionMenuItems(model: model))),
        ]
        menus.forEach { $0.update() }
        let item = try #require(menus.flatMap(\.items).first { $0.title == title }, "\(title)")
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
        await settle()
    }

    /// Clicks or drags on the large photo, from one place in the window to another.
    func useMouse(from start: NSPoint, to end: NSPoint? = nil) async throws {
        try await drag(along: [start] + (end.map { [$0] } ?? []))
    }

    /// Presses the button at the first of these places, moves the mouse to each of the others,
    /// and releases it at the last.
    ///
    /// - Parameter check: Called after each move with its number, from 1.
    func drag(along places: [NSPoint], check: (Int) async throws -> Void = { _ in }) async throws {
        let photo = try #require(largePhoto)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let start = try #require(places.first), end = try #require(places.last)
        photo.mouseDown(with: try event(.leftMouseDown, start))
        for (number, place) in places.enumerated().dropFirst() {
            photo.mouseDragged(with: try event(.leftMouseDragged, place))
            try await check(number)
        }
        photo.mouseUp(with: try event(.leftMouseUp, end))
        await settle()
    }

    /// Turns the mouse wheel over the large photo, so that the photo moves by so many points to
    /// the right and up.
    ///
    /// The event counts lines, because macOS ends the test process for one that counts points,
    /// as a trackpad does.
    func turnWheel(x: CGFloat, y: CGFloat) throws {
        let scrollView = try #require(largePhoto?.enclosingScrollView)
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0))
        // Not the modifier keys that someone holds down on this Mac right now.
        event.flags = []
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -y / scrollView.verticalLineScroll)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: x / scrollView.horizontalLineScroll)
        scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
    }

    /// Presses a button as VoiceOver does.
    func pressButton(_ name: String) async throws {
        var found: NSObject?
        func search(_ element: NSObject) {
            guard found == nil, element.responds(to: NSSelectorFromString("accessibilityRole")) else {
                return
            }
            if element.value(forKey: "accessibilityRole") as? String == "AXButton",
               element.value(forKey: "accessibilityLabel") as? String == name {
                found = element
                return
            }
            (element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).forEach(search)
        }
        search(try #require(window.contentView))
        let button = try #require(found, "\(name)")
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        await settle()
    }

    /// The texts beside the sidebar.
    func texts() throws -> [String] { try Array(textFrames().keys) }

    /// The same with where each one is on the screen.
    func textFrames() throws -> [String: NSRect] {
        try controls(["AXStaticText"], named: { text in
            ["accessibilityLabel", "accessibilityValue"].compactMap {
                text.value(forKey: $0) as? String
            }.first { !$0.isEmpty } ?? ""
        })
    }
}
#endif
