import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The places where cells are shown, at the smallest and the largest size of each.
enum CellPlace: CaseIterable {
    case smallestInGrid
    case largestInGrid
    /// At the size it has at first, which is the smallest.
    case filmstrip
    case largestInFilmstrip

    static let filmstrips: [CellPlace] = [.filmstrip, .largestInFilmstrip]

    var layout: ThumbnailGridViewLayout { Self.filmstrips.contains(self) ? .filmstrip : .grid }

    var requestedSide: Double {
        switch self {
        case .smallestInGrid: ThumbnailGridMetrics.minimumSide
        case .largestInGrid: ThumbnailGridMetrics.maximumSide
        case .filmstrip: ThumbnailGridMetrics.minimumFilmstripSide
        case .largestInFilmstrip: ThumbnailGridMetrics.maximumFilmstripSide
        }
    }

    var side: Double { ThumbnailGridMetrics.thumbnailSide(layout: layout, requested: requestedSide) }
    var cellSize: CGSize { ThumbnailGridMetrics.cellSize(layout: layout, requested: requestedSide) }
}

/// The shapes of photos, with the pixels that a thumbnail of each has.
enum PhotoShape: CaseIterable {
    case landscape
    case portrait
    case square

    var pixels: (width: Int, height: Int) {
        switch self {
        case .landscape: return (512, 340)
        case .portrait: return (340, 512)
        case .square: return (512, 512)
        }
    }
}

/// A thumbnail in one color. Gray by default, so that all color in a cell comes
/// from its label or its selection.
func loadedThumbnail(
    _ shape: PhotoShape,
    color: NSColor = NSColor(white: 0.5, alpha: 1),
    scale: Double = 1
) throws -> ThumbnailState {
    let size = try #require(PixelSize(
        width: Int(Double(shape.pixels.width) * scale), height: Int(Double(shape.pixels.height) * scale)))
    let color = try #require(color.usingColorSpace(.displayP3))
    let pixel = [color.blueComponent, color.greenComponent, color.redComponent, 1]
        .map { UInt8(($0 * 255).rounded()) }
    // Not in a loop: some tests make 2,000 of these, and unoptimized test code is slow.
    var pixels = Data(count: size.width * size.height * LargePhoto.bytesPerPixel)
    pixels.withUnsafeMutableBytes { bytes in
        if let start = bytes.baseAddress { memset_pattern4(start, pixel, bytes.count) }
    }
    let photo = try #require(LargePhoto(size: size, fullSize: size, pixels: pixels))
    return .loaded(try #require(DecodedThumbnail(photo)))
}

/// - Parameters:
///   - milliseconds: How long a video is.
///   - pixels: The size of the photo or video as the catalog has it. Without one, only its thumbnail
///     says which shape it has.
///   - orientation: How the photo is turned from there to be upright.
func cellItem(
    named name: String = "beach.jpg",
    kind: MediaKind = .photo,
    milliseconds: Int64? = 42_000,
    pixels: (width: Int, height: Int)? = nil,
    orientation: PhotoOrientation = .up,
    isMissing: Bool = false,
    label: ChidoriDomain.Label? = nil,
    rating: Rating = .unrated,
    hasKeywords: Bool = false
) throws -> MediaItem {
    let metadata: TechnicalMetadata = switch kind {
    case .photo: .photo(try PhotoMetadata(
        captureDate: 100, width: pixels?.width, height: pixels?.height, orientation: orientation))
    case .video: .video(try VideoMetadata(width: pixels?.width, height: pixels?.height, durationMilliseconds: milliseconds))
    case .unsupported: .unsupported
    }
    return try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 1,
        kind: kind,
        path: try RelativePath("Library/\(name)"),
        metadata: metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 1_000,
        contentFingerprint: nil,
        isMissing: isMissing,
        colorLabel: label,
        rating: rating,
        hasKeywords: hasKeywords
    )
}

extension ThumbnailCollectionItem {
    /// For tests that aren't about the user's own names for the labels.
    func configure(item: MediaItem, state: ThumbnailState?, layout: ThumbnailGridViewLayout = .grid) {
        configure(item: item, state: state, labels: .colors, layout: layout)
    }

    /// What macOS gets when it asks for the tooltip in the middle of one of the cell's parts, or of
    /// the photo.
    func tooltip(over part: NSView? = nil) -> String {
        view.layoutSubtreeIfNeeded()
        let part = part ?? view.subviews[0]
        return tooltip(at: view.convert(NSPoint(x: part.bounds.midX, y: part.bounds.midY), from: part))
    }

    /// The view with the photo or a symbol.
    var pictureView: NSImageView? { view.subviews.lazy.compactMap { $0 as? NSImageView }.first }

    /// Whether the photo is taking the place of the plain area right now.
    var isFadingIn: Bool { pictureView?.layer?.animation(forKey: kCATransition) != nil }

    /// Above the photo the name, and below it the rating with the state at the left, and the color label
    /// at the right.
    var texts: [NSTextField] { view.subviews.compactMap { $0 as? NSTextField } }
    /// The left end of the line below the photo, with rating and state.
    var line: NSTextField? { texts.dropFirst().first }
    /// The right end of it, with the color label.
    var labelText: NSTextField? { texts.last }

    /// Whether the line has no room for both of its ends, so that one lies over the other or AppKit cuts
    /// it off: then it offers a larger frame.
    var isLineCutOff: Bool {
        view.layoutSubtreeIfNeeded()
        let ends = texts.dropFirst()
        let width = ends.reduce(0) { $0 + $1.attributedStringValue.size().width }
        return ends.contains {
            width > $0.bounds.width - 4 + 0.01 || $0.cell?.expansionFrame(withFrame: $0.bounds, in: $0) != .zero
        }
    }

    /// The tooltip over the last letters of the color label.
    func tooltipOverLabel() throws -> String {
        view.layoutSubtreeIfNeeded()
        let field = try #require(labelText)
        return tooltip(at: view.convert(NSPoint(x: field.bounds.maxX - 8, y: field.bounds.midY), from: field))
    }
}

/// A real cell with the size that the grid or filmstrip gives it, in a window
/// that is never shown.
@MainActor
final class CellOnScreen {
    let cell = ThumbnailCollectionItem()
    let place: CellPlace
    private let window: NSWindow

    init(_ place: CellPlace, appearance: NSAppearance.Name = .aqua) {
        self.place = place
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: place.cellSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let content = NSView(frame: NSRect(origin: .zero, size: place.cellSize))
        content.wantsLayer = true
        window.contentView = content
        cell.view.frame = content.bounds
        // As in the view that has the keyboard.
        cell.isEmphasized = true
        content.addSubview(cell.view)
    }

    func close() {
        window.close()
    }

    func use(_ appearance: NSAppearance.Name) {
        window.appearance = NSAppearance(named: appearance)
    }

    /// Where the text is that is filled for the active photo: its name, or the only line in the
    /// filmstrip. In points from the cell's top left corner.
    var filledText: CGRect {
        let isGrid = place.layout == .grid
        return CGRect(
            x: 5, y: isGrid ? 3 : thumbnail.maxY + ThumbnailGridMetrics.margin, width: place.cellSize.width - 10,
            height: isGrid ? ThumbnailGridMetrics.nameHeight : ThumbnailGridMetrics.filmstripCaptionHeight)
    }

    /// The square with the photo, in points from the cell's top left corner.
    var thumbnail: CGRect {
        CGRect(x: 10, y: ThumbnailGridMetrics.aboveThumbnail(place.layout), width: place.side, height: place.side)
    }

    /// As after the user has waited for a second.
    func showLoading(_ item: MediaItem) {
        show(item, .loading)
        cell.showsLoadingSymbol = true
    }

    func show(_ item: MediaItem, _ state: ThumbnailState? = nil, labels: ColorLabelText = .colors) {
        cell.configure(item: item, state: state, labels: labels, layout: place.layout)
    }

    /// Where a badge is, in points from the cell's top left corner. Nil without one.
    func frame(of badge: (ThumbnailCollectionItem) -> NSView?) throws -> CGRect? {
        _ = try picture()
        guard let badge = badge(cell) else { return nil }
        let frame = badge.convert(badge.bounds, to: cell.view)
        return CGRect(
            x: frame.minX, y: cell.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Draws the cell as it looks in the window, with two pixels per point.
    func picture() throws -> CellPicture {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let size = place.cellSize
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        context.scaleBy(x: 2, y: 2)
        let content = try #require(window.contentView)
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        }
        context.fill(CGRect(origin: .zero, size: size))
        try #require(content.layer).render(in: context)
        return CellPicture(bitmap: bitmap, thumbnail: thumbnail)
    }
}

/// The contrast of a text's color to a gray background, from 0 (black) to 1 (white).
/// Measured with colors, because `CellOnScreen` draws texts twice, which makes a
/// half-transparent color stronger than it is on the screen.
@MainActor
func contrast(of color: NSColor, onWhite white: Double, in appearance: NSAppearance.Name) throws -> Double {
    var resolved: NSColor?
    try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
        resolved = color.usingColorSpace(.sRGB)
    }
    let text = try #require(resolved)
    func pixel(_ value: Double) -> CellPicture.Pixel {
        let byte = UInt8((value * 255).rounded())
        return .init(red: byte, green: byte, blue: byte)
    }
    let mixed = text.redComponent * text.alphaComponent + white * (1 - text.alphaComponent)
    return pixel(mixed).contrast(to: pixel(white))
}

/// The pixels of a drawn cell. Positions are in points from its top left corner.
struct CellPicture {
    struct Pixel: Hashable {
        let red, green, blue: UInt8

        /// 0 for gray, 1 for a pure color.
        var saturation: Double {
            let high = Double(max(red, green, blue))
            return high == 0 ? 0 : (high - Double(min(red, green, blue))) / high
        }

        /// The relative luminance of WCAG, from 0 (black) to 1 (white).
        var luminance: Double {
            func linear(_ value: UInt8) -> Double {
                let part = Double(value) / 255
                return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        /// The contrast ratio of WCAG, from 1 to 21.
        func contrast(to other: Pixel) -> Double {
            let (one, two) = (luminance, other.luminance)
            return (max(one, two) + 0.05) / (min(one, two) + 0.05)
        }
    }

    let bitmap: NSBitmapImageRep
    /// The square with the thumbnail.
    let thumbnail: CGRect

    /// The color of the cell, beside its name or its photo.
    var cell: Pixel { self[1, 2] }
    /// All of the cell inside of the hairline around it.
    var inside: CGRect {
        CGRect(x: 0, y: 0, width: Double(bitmap.pixelsWide) / 2, height: Double(bitmap.pixelsHigh) / 2)
            .insetBy(dx: 0.5, dy: 0.5)
    }
    /// Everything below the thumbnail and the space around it.
    var captions: CGRect {
        CGRect(x: inside.minX, y: thumbnail.maxY + 4, width: inside.width, height: inside.maxY - thumbnail.maxY - 4)
    }

    subscript(x: Double, y: Double) -> Pixel {
        let data = bitmap.bitmapData! + Int(y * 2) * bitmap.bytesPerRow + Int(x * 2) * 4
        return Pixel(red: data[0], green: data[1], blue: data[2])
    }

    /// The different colors in an area.
    func colors(in area: CGRect) -> Set<Pixel> {
        var colors: Set<Pixel> = []
        forEachRun(in: area) { pixel, _, _ in colors.insert(pixel) }
        return colors
    }

    /// The part of the thumbnail above the row where badges are.
    var aboveBadges: CGRect { CGRect(x: thumbnail.minX, y: thumbnail.minY, width: thumbnail.width, height: thumbnail.height - 20) }

    /// Whether every pixel in the thumbnail's square is the same, or in all of it above the badges.
    func showsSameThumbnail(as other: CellPicture, aboveBadges isAboveBadges: Bool = false) -> Bool {
        guard thumbnail == other.thumbnail, let mine = bitmap.bitmapData, let theirs = other.bitmap.bitmapData else {
            return false
        }
        let start = Int(thumbnail.minX) * 2 * 4
        let area = isAboveBadges ? aboveBadges : thumbnail
        return (Int(area.minY) * 2..<Int(area.maxY) * 2).allSatisfy { row in
            memcmp(mine + row * bitmap.bytesPerRow + start,
                   theirs + row * other.bitmap.bytesPerRow + start,
                   Int(thumbnail.width) * 2 * 4) == 0
        }
    }

    /// The smallest rectangle around the pixels that match, or nil without any.
    func bounds(in area: CGRect, of matches: (Pixel) -> Bool) -> CGRect? {
        var known: [Pixel: Bool] = [:]
        var found: CGRect?
        forEachRun(in: area) { pixel, columns, row in
            let isMatch = known[pixel] ?? matches(pixel)
            known[pixel] = isMatch
            guard isMatch else { return }
            let run = CGRect(x: Double(columns.lowerBound) / 2, y: Double(row) / 2,
                             width: Double(columns.count) / 2, height: 0.5)
            found = found?.union(run) ?? run
        }
        return found
    }

    /// Goes through each row in runs of equal pixels. A cell has up to 470,000
    /// pixels but few runs, and unoptimized test code is slow.
    private func forEachRun(in area: CGRect, _ body: (Pixel, Range<Int>, Int) -> Void) {
        guard let data = bitmap.bitmapData else { return }
        let columns = Int(area.minX * 2)..<Int(area.maxX * 2)
        for row in Int(area.minY * 2)..<Int(area.maxY * 2) {
            let line = UnsafeRawPointer(data + row * bitmap.bytesPerRow)
            var start = columns.lowerBound
            while start < columns.upperBound {
                let value = line.load(fromByteOffset: start * 4, as: UInt32.self)
                var end = start + 1
                while end < columns.upperBound, line.load(fromByteOffset: end * 4, as: UInt32.self) == value {
                    end += 1
                }
                body(self[Double(start) / 2, Double(row) / 2], start..<end, row)
                start = end
            }
        }
    }
}
