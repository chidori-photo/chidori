import AppKit

/// The bar on the icon in the Dock.
struct DockBar: Equatable {
    /// How much of it is full, from 0 to 100.
    let percent: Int
    let isPaused: Bool
}

/// Port for the app's icon in the Dock. No test may change the real one.
@MainActor
protocol DockIcon {
    /// Puts this bar on the icon, or shows the usual icon for nil.
    func show(_ bar: DockBar?)
}

/// The real icon. macOS has no bar for it: an app gives the tile a view, which then draws the
/// icon too, and says when to draw it again.
struct SystemDockIcon: DockIcon {
    private let tile: NSDockTile

    /// Tests pass a tile that isn't in the Dock.
    init(tile: NSDockTile = NSApplication.shared.dockTile) {
        self.tile = tile
    }

    func show(_ bar: DockBar?) {
        // Without a view, macOS draws the usual icon by itself.
        tile.contentView = bar.map { DockIconView(bar: $0, size: tile.size) }
        tile.display()
    }
}

/// The app's icon with a bar on it.
///
/// Black with a white edge and white inside, so that it can be seen on any icon and any Dock.
/// It has no color, because states have none (DESIGN.md).
final class DockIconView: NSView {
    private let bar: DockBar
    private let icon: NSImage

    /// - Parameter icon: As macOS gives it to the app, it already has the style that the user
    ///   chose for all icons, such as clear or tinted.
    init(bar: DockBar, size: NSSize, icon: NSImage = NSApplication.shared.applicationIconImage) {
        self.bar = bar
        self.icon = icon
        super.init(frame: NSRect(origin: .zero, size: size))
    }

    /// Only for views from a file made with Interface Builder, which chidori has none of.
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        icon.draw(in: bounds)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // From here on, the icon is 128 wide and high, whatever size it has. In a small Dock,
        // 8 of these are one point.
        let scale = AffineTransform(scaleByX: bounds.width / 128, byY: bounds.height / 128)
        (scale as NSAffineTransform).concat()
        drawBar()
        if bar.isPaused {
            drawPauseSign()
        }
    }

    private func drawBar() {
        // Multiples of 8 are whole pixels in the smallest Dock, also without a Retina display.
        let inside = NSRect(x: 24, y: 24, width: 80, height: 8)
        fillCapsule(inside.insetBy(dx: -6, dy: -6), .white)
        fillCapsule(inside.insetBy(dx: -4, dy: -4), .black)
        // Cut off straight at the right, so that a nearly empty one isn't a dot.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: inside, xRadius: inside.height / 2, yRadius: inside.height / 2).addClip()
        NSColor.white.setFill()
        NSRect(
            x: inside.minX, y: inside.minY,
            width: inside.width * Double(bar.percent) / 100, height: inside.height
        ).fill()
    }

    private func drawPauseSign() {
        let disc = NSRect(x: 60, y: 42, width: 48, height: 48)
        fillCapsule(disc, .white)
        fillCapsule(disc.insetBy(dx: 2, dy: 2), .black)
        let look = NSImage.SymbolConfiguration(pointSize: 30, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let sign = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(look) else {
            return
        }
        sign.draw(in: NSRect(
            x: disc.midX - sign.size.width / 2, y: disc.midY - sign.size.height / 2,
            width: sign.size.width, height: sign.size.height))
    }

    private func fillCapsule(_ frame: NSRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2).fill()
    }
}

#if DEBUG
#Preview("Dock icon, indexing") {
    DockIconView(bar: DockBar(percent: 40, isPaused: false), size: NSSize(width: 128, height: 128))
}

#Preview("Dock icon, paused") {
    DockIconView(bar: DockBar(percent: 40, isPaused: true), size: NSSize(width: 128, height: 128))
}
#endif
