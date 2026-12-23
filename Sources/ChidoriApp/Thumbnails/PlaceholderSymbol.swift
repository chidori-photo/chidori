import AppKit

/// The symbols that stand in for a thumbnail, and the one below a video in the
/// filmstrip. Each is drawn once, and all cells share the picture.
///
/// A symbol from the system is a drawing, not a picture, so AppKit draws it anew
/// for every image view and size. That took about half of the main thread's time
/// while scrolling.
@MainActor
enum PlaceholderSymbol: String {
    case photo
    case document = "doc"
    case warning = "exclamationmark.triangle"
    case video = "video.fill"

    /// Small, so that symbols stand back behind the photos. All thumbnail sizes
    /// show the same picture without scaling it. The video's stands in a line of text.
    private var pointSize: CGFloat { self == .video ? 9 : 20 }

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

    /// Draws the symbol for a Retina display, which has two pixels per point.
    private func draw() -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: rawValue, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) else {
            return nil
        }
        // Whole points, so that no pixel is only half covered.
        let size = NSSize(width: symbol.size.width.rounded(.up), height: symbol.size.height.rounded(.up))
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
