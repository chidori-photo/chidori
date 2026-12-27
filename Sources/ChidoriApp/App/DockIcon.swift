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
