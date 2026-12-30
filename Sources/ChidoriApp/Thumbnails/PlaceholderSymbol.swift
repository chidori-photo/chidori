import AppKit
import ChidoriDomain

/// The symbols that stand in for a thumbnail, and those below a rejected photo or on the
/// badges. Each is drawn once, and all cells share the picture.
///
/// A symbol from the system is a drawing, not a picture, so AppKit draws it anew
/// for every image view and size. That took about half of the main thread's time
/// while scrolling.
@MainActor
enum PlaceholderSymbol {
    /// The thumbnail is loading, and that takes long.
    case photo, video
    /// No thumbnail can be shown: it failed, or the details of the item couldn't be read. The
    /// same for photos and videos.
    case failed
    case missing
    case unsupported
    /// The one below a rejected photo, in the line of text in the grid and in the filmstrip's
    /// smaller one.
    case rejectedInText, rejectedInSmallestText
    /// The one on the badge of a photo with keywords.
    case keywordsOnBadge
    /// The one on the pill of a video, before its length.
    case videoOnBadge
    /// The one on the badge of a missing photo that still has its thumbnail.
    case missingOnBadge

    /// - Parameter kind: Nil if it isn't known yet.
    static func loading(_ kind: MediaKind?) -> PlaceholderSymbol { kind == .video ? .video : .photo }

    /// What stands in for the thumbnail of this item.
    static func standIn(for item: MediaItem, hasFailed: Bool) -> PlaceholderSymbol {
        guard !item.isMissing else { return .missing }
        return switch item.kind {
        case .unsupported: .unsupported
        case .photo where hasFailed, .video where hasFailed: .failed
        case .photo, .video: .loading(item.kind)
        }
    }

    /// The name of an SF Symbol, one of the system's icons.
    private var name: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .failed: "photo.badge.exclamationmark"
        case .missing: "exclamationmark.triangle"
        case .unsupported: "doc"
        case .rejectedInText, .rejectedInSmallestText: RatingText.rejectedSymbol
        case .keywordsOnBadge: "tag.fill"
        case .videoOnBadge: "play.fill"
        case .missingOnBadge: "exclamationmark.triangle.fill"
        }
    }

    /// Small, so that symbols stand back behind the photos. All thumbnail sizes
    /// show the same picture without scaling it.
    private var pointSize: CGFloat {
        switch self {
        case .rejectedInText: 10
        case .rejectedInSmallestText, .keywordsOnBadge, .videoOnBadge, .missingOnBadge: 9
        // The mark at its corner makes it wider than the others.
        case .failed: 17
        case .photo, .video, .missing, .unsupported: 20
        }
    }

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
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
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
