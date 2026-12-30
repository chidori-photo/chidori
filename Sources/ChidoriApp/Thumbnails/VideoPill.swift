import AppKit

/// What tells a video from a photo: a white play triangle and the length on a dark pill, over the
/// lower left corner of the thumbnail (The Badge Rule in docs/design/grid.md).
///
/// Without room for the length, or if nobody knows it, it is a square with only the triangle. That
/// stays in the same place when the length comes.
final class VideoPill: ThumbnailBadge, NSViewToolTipOwner {
    /// A length with its triangle, drawn once for all videos that are as long. A class, because
    /// `NSCache` takes no structs.
    private final class LengthPicture {
        let width: CGFloat
        let contents: Any

        init(width: CGFloat, contents: Any) {
            self.width = width
            self.contents = contents
        }
    }

    /// Nil if nobody knows it.
    var length: VideoLength?
    /// Nil while there is only the triangle.
    private var lengthPicture: LengthPicture?
    private var toolTipTag: ToolTipTag?

    var showsLength: Bool { lengthPicture != nil }

    init() {
        super.init(.videoOnBadge)
        // VoiceOver says it with the video and doesn't stop here.
        setAccessibilityLabel("Video")
        renewToolTipArea()
    }

    // MARK: - With or without the length

    /// How wide the pill can be on a photo as wide as this, with a margin on both of its sides.
    ///
    /// The room for one badge at the right is kept free whether the video has it or not, so that the
    /// length doesn't go when the video gets a keyword.
    static func room(onPhotoOfWidth width: CGFloat, badgesAtRight count: Int) -> CGFloat {
        width - 3 * inset - (side + gap) * CGFloat(max(1, count)) + gap
    }

    /// Shows the length if all of it has room.
    func fit(onPhotoOfWidth width: CGFloat, badgesAtRight count: Int, _ role: TextRole) {
        var picture = length.flatMap { Self.picture(of: $0.text, role) }
        let room = Self.room(onPhotoOfWidth: width, badgesAtRight: count)
        if let width = picture?.width, width > room {
            picture = nil
        }
        if picture !== lengthPicture {
            lengthPicture = picture
            needsDisplay = true
        }
        let size = NSSize(width: picture?.width ?? Self.side, height: Self.side)
        if frame.size != size {
            setFrameSize(size)
        }
    }

    // MARK: - Drawing

    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = showsLength ? Self.side / 2 : 0
    }

    override var picture: Any? { lengthPicture?.contents ?? super.picture }

    /// The triangle leaves some of its square free, so the text begins a little before its end.
    private static let textStart = side - 1
    /// How much is free after it. The digits have some room of their own.
    private static let textEnd: CGFloat = 4

    /// Digits of equal width, so all lengths with as many digits are equally wide.
    private static func font(_ role: TextRole) -> NSFont {
        .monospacedDigitSystemFont(ofSize: NSFont.role(role).pointSize, weight: .medium)
    }

    private static func width(of text: NSAttributedString) -> CGFloat {
        (textStart + text.size().width + textEnd).rounded(.up)
    }

    /// The last ones that were seen, of about 15 KB each: a library has videos of thousands of lengths.
    private static let pictures: NSCache<NSString, LengthPicture> = {
        let pictures = NSCache<NSString, LengthPicture>()
        pictures.countLimit = 500
        return pictures
    }()

    private static func picture(of text: String, _ role: TextRole) -> LengthPicture? {
        let key = "\(role) \(text)" as NSString
        if let picture = pictures.object(forKey: key) {
            return picture
        }
        let font = font(role)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let width = width(of: string)
        guard let contents = contents(width: width, symbol: .videoOnBadge, drawingMore: {
            // Without options, the place is where the digits stand. On whole pixels, they are sharp.
            let bottom = (side - font.capHeight).rounded() / 2
            string.draw(with: NSRect(x: textStart, y: bottom, width: 0, height: 0))
        }) else {
            return nil
        }
        let picture = LengthPicture(width: width, contents: contents)
        pictures.setObject(picture, forKey: key)
        return picture
    }

    // MARK: - Tooltip

    var tooltipText: String { length.map { "Video, \($0.words)" } ?? "Video" }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        renewToolTipArea()
    }

    /// The area of a tooltip doesn't grow with its view.
    private func renewToolTipArea() {
        toolTipTag.map(removeToolTip)
        toolTipTag = addToolTip(bounds, owner: self, userData: nil)
    }

    /// Asked only when macOS is about to show it.
    func view(
        _ view: NSView, stringForToolTip tag: ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        tooltipText
    }
}
