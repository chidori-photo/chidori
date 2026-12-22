import AppKit

/// The symbols that stand in for a thumbnail. Each is drawn once, and all cells
/// share the picture.
///
/// A symbol from the system is a drawing, not a picture, so AppKit draws it anew
/// for every image view and size. That took about half of the main thread's time
/// while scrolling.
@MainActor
enum PlaceholderSymbol: String {
    case photo
    case document = "doc"
    case warning = "exclamationmark.triangle"

    private static var drawn: [PlaceholderSymbol: NSImage] = [:]

    /// The symbol as a *template* image: only its shape counts. The image view
    /// fills the shape with the right color for light or dark mode and for
    /// increased contrast, so one picture is enough for all of them.
    var image: NSImage? {
        if let image = Self.drawn[self] {
            return image
        }
        let image = draw()
        image?.isTemplate = true
        Self.drawn[self] = image
        return image
    }

    /// Draws the symbol for the largest thumbnail on a Retina display, which has
    /// two pixels per point. Smaller thumbnails scale the picture down.
    private func draw() -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: rawValue, accessibilityDescription: nil) else {
            return nil
        }
        let side = CGFloat(ThumbnailGridMetrics.maximumSide)
        let scale = side / max(symbol.size.width, symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2),
            pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return symbol
        }
        // The size is in points. With twice as many pixels, AppKit draws at
        // double resolution.
        bitmap.size = size
        // AppKit draws into the "current" context, a global setting that must be
        // put back afterwards.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        symbol.draw(in: NSRect(origin: .zero, size: size))
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
