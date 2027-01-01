import AppKit

/// A badge over a lower corner of a photo: a white symbol on a dark, round shape (The Badge Rule in
/// docs/design/grid.md). Keywords and missing are at the right, and the one of a video at the left
/// (`VideoPill`).
///
/// It leaves clicks to the collection view behind it, as the rest of the cell does. All badges
/// with the same symbol share one picture, so nothing is drawn while scrolling.
class ThumbnailBadge: NSView {
    static let side: CGFloat = 16
    /// How far the first one is from the edges of the photo. The outline of the active one is in
    /// between.
    static let inset: CGFloat = 4
    /// How far two of them are apart.
    static let gap: CGFloat = 2

    private let symbol: PlaceholderSymbol

    init(_ symbol: PlaceholderSymbol) {
        self.symbol = symbol
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // A layer with a picture and not `draw`, which would draw each badge anew.
    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls it again when the appearance changes, also for Increase Contrast.
    override func updateLayer() {
        // Over a white photo, the lighter one still has a contrast of 7:1 to the symbol.
        layer?.backgroundColor = NSColor.black.withAlphaComponent(CountStyle.increasesContrast() ? 1 : 0.65).cgColor
        layer?.contents = picture
        layer?.cornerRadius = Self.side / 2
    }

    /// White, without the dark behind it.
    var picture: Any? { Self.picture(of: symbol) }

    private static var pictures: [PlaceholderSymbol: Any] = [:]

    private static func picture(of symbol: PlaceholderSymbol) -> Any? {
        if let picture = pictures[symbol] {
            return picture
        }
        let contents = contents(width: side, symbol: symbol)
        pictures[symbol] = contents
        return contents
    }

    /// As large as the badge, so that it fits at every resolution.
    ///
    /// - Parameter drawMore: Draws what is right of the symbol, which is in the first square.
    static func contents(
        width: CGFloat, symbol: PlaceholderSymbol, drawingMore drawMore: @escaping () -> Void = {}
    ) -> Any? {
        guard let image = symbol.image else {
            return nil
        }
        let picture = NSImage(size: NSSize(width: width, height: side), flipped: false) { area in
            // At two pixels per point, half a point is a whole pixel, so none is only half covered.
            image.draw(at: NSPoint(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2),
                       from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.white.set()
            area.fill(using: .sourceAtop)
            drawMore()
            return true
        }
        return picture.layerContents(forContentsScale: 2)
    }
}
