// Covers what the Dock icon looks like, in features/app/dock-icon.feature.
import AppKit
import Testing
@testable import ChidoriApp

/// A tile that isn't in the Dock. AppKit's own functions would crash without a real one.
private final class RecordingTile: NSDockTile {
    private(set) var drawings: [Bool] = []
    private var view: NSView?

    override var size: NSSize { NSSize(width: 128, height: 128) }
    override var contentView: NSView? {
        get { view }
        set { view = newValue }
    }

    /// Whether the usual icon was replaced each time.
    override func display() { drawings.append(contentView != nil) }
}

@MainActor
@Test(arguments: [false, true])
func theDockIconHasTheBarUntilItIsTakenAway(isSystem: Bool) {
    let tile = RecordingTile()
    let fake = FakeDockIcon()
    let port: any DockIcon = isSystem ? SystemDockIcon(tile: tile) : fake
    var drawings: [Bool] { isSystem ? tile.drawings : fake.bars.map { $0 != nil } }

    port.show(DockBar(percent: 10, isPaused: false))
    #expect(drawings == [true])
    port.show(DockBar(percent: 10, isPaused: true))
    #expect(drawings == [true, true])
    port.show(nil)
    #expect(drawings == [true, true, false])
}

/// The icon in a picture of this many pixels.
@MainActor
private struct DrawnIcon {
    let pixels: Int
    let bitmap: NSBitmapImageRep

    /// - Parameter gray: The color of the whole icon, from black (0) to white (1).
    init(_ bar: DockBar, gray: Double, pixels: Int) throws {
        self.pixels = pixels
        let icon = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { frame in
            NSColor(deviceWhite: gray, alpha: 1).setFill()
            frame.fill()
            return true
        }
        bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let view = DockIconView(bar: bar, size: NSSize(width: pixels, height: pixels), icon: icon)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context: NSGraphicsContext = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.current = context
        view.draw(view.bounds)
    }

    /// The pixels at this part of the width, from top to bottom.
    func column(_ part: Double) -> [CellPicture.Pixel] {
        let x = Int(Double(pixels) * part)
        return (0..<pixels).map { y in
            let data = bitmap.bitmapData! + y * bitmap.bytesPerRow + x * 4
            return CellPicture.Pixel(red: data[0], green: data[1], blue: data[2])
        }
    }

    /// The strongest contrast between two pixels at the same place in both pictures.
    func contrast(to other: DrawnIcon, at part: Double) -> Double {
        zip(column(part), other.column(part)).map { $0.contrast(to: $1) }.max() ?? 1
    }
}

/// 16 points is the smallest size of the Dock, which is 32 pixels on a Retina display.
@MainActor
@Test(arguments: [0, 0.5, 1], [16, 32, 256])
func iCanTellHowFullTheBarIs(gray: Double, pixels: Int) throws {
    let little = try DrawnIcon(DockBar(percent: 25, isPaused: false), gray: gray, pixels: pixels)
    let much = try DrawnIcon(DockBar(percent: 75, isPaused: false), gray: gray, pixels: pixels)
    #expect(little.contrast(to: much, at: 0.5) >= 3, "the middle is empty in one and full in the other")
    #expect(little.contrast(to: much, at: 0.3) < 1.1, "both are full there")
    #expect(little.contrast(to: much, at: 0.82) < 1.1, "both are empty there")
    // The first column has nothing but the icon.
    let icon = try #require(much.column(0).first)
    for part in [0.3, 0.5] {
        #expect(much.column(part).contains { $0.contrast(to: icon) >= 3 }, "the bar stands out")
    }
}

/// On a dark icon, only its edge shows it.
@MainActor
@Test(arguments: [0, 0.5, 1], [32, 256])
func iSeeAnEmptyBar(gray: Double, pixels: Int) throws {
    let empty = try DrawnIcon(DockBar(percent: 0, isPaused: false), gray: gray, pixels: pixels)
    let icon = try #require(empty.column(0).first)
    #expect(empty.column(0.5).contains { $0.contrast(to: icon) >= 3 })
}

@MainActor
@Test(arguments: [0, 0.5, 1], [16, 32, 256])
func iCanTellAPausedJobWithoutColor(gray: Double, pixels: Int) throws {
    let running = try DrawnIcon(DockBar(percent: 50, isPaused: false), gray: gray, pixels: pixels)
    let paused = try DrawnIcon(DockBar(percent: 50, isPaused: true), gray: gray, pixels: pixels)
    let sign = (0..<pixels).map { paused.column((Double($0) + 0.5) / Double(pixels)) }
    #expect(sign.joined().allSatisfy { $0.saturation == 0 }, "it isn't the color that differs")
    #expect(running.contrast(to: paused, at: 0.65) >= 3)
    let bar = pixels * 3 / 4
    for column in 0..<pixels {
        let part = (Double(column) + 0.5) / Double(pixels)
        #expect(running.column(part)[bar...] == paused.column(part)[bar...], "the bar stays")
    }
}
