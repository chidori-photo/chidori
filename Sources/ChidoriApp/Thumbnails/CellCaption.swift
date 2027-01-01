import AppKit
import ChidoriDomain

/// What the line below a photo has at its two ends.
struct CellTexts {
    /// At the left: the rating, and then the state.
    let ratingAndState: NSAttributedString
    /// At the right: a dot in the color of the label, and its name. Empty without a label.
    let label: NSAttributedString
    /// How wide that is.
    let labelWidth: CGFloat
}

/// The line below a photo, in the grid and in the filmstrip: at the left the rating and the state, and
/// at the right the color label.
///
/// Stars and dot are characters of the text, so they always stay next to the name and
/// need no view of their own. Each text is put together once, and all cells share
/// it (`CaptionCache`). The badge over the thumbnail tells a video from a photo, so it takes no room here.
///
/// Where that has no room, this gives way, in this order, until it fits:
/// 1. Several stars become a star with their number, and "Rejected" its symbol alone. The filmstrip
///    never has more than one star.
/// 2. The spaces between the parts get narrower, so that few names lose a letter.
/// 3. The label's name gets shorter, down to its first letter. A color without one would be a
///    label by color alone. The tooltip and VoiceOver have the whole name.
/// 4. The state is cut off. In the grid, "Missing" never comes to that, because beside a
///    single letter the spaces may get narrower still.
@MainActor
enum CellCaption {
    /// What is behind the line: nothing, or the color of the selection below the active photo of the
    /// filmstrip, which has no name to fill.
    enum Fill {
        case none
        case blue
        /// While the keys go elsewhere.
        case gray
    }

    private struct Key: Hashable {
        let detail: String
        let label: LabelInCaption?
        let rating: Rating
        let layout: ThumbnailGridViewLayout
        let fill: Fill
        /// How much room the line has. Nil if it looks the same at every width.
        let lineWidth: CGFloat?

        var role: TextRole { layout == .grid ? .small : .smallest }
    }

    /// How much narrower each space may get, of the 3.2 points that it has in the grid.
    private static let narrower: CGFloat = 2.3
    /// Beside a single letter, all of it, because each dot has some room of its own.
    private static let gone: CGFloat = 3.2
    /// What is free between the two ends at least, before it gets narrower like a space.
    private static let gap: CGFloat = 6

    private static var made = CaptionCache<Key, CellTexts>()

    /// - Parameter lineWidth: How much room both ends have together.
    static func texts(
        detail: String, label: LabelInCaption?, rating: Rating, layout: ThumbnailGridViewLayout,
        fill: Fill = .none, lineWidth: CGFloat
    ) -> CellTexts {
        // A rating, a color or a state that is alone has room below every photo.
        let partCount = [rating != .unrated, label != nil, !detail.isEmpty].count(where: \.self)
        let key = Key(
            detail: detail, label: label, rating: rating, layout: layout, fill: fill,
            lineWidth: partCount > 1 || label?.isOwn == true ? lineWidth : nil)
        return made.text(for: key) { fitting(key) }
    }

    /// Both ends while they are put together.
    @MainActor
    private struct Ends {
        let start: CaptionLine
        let end: CaptionLine
        /// What is free between them.
        let gap: CGFloat

        var spaceCount: Int { start.spaceCount + end.spaceCount + (gap > 0 ? 1 : 0) }
        var width: CGFloat { start.text.size().width + gap + end.text.size().width }

        var texts: CellTexts {
            // Not the ones that were put together piece by piece: a text field makes a copy of a text
            // that could still change.
            CellTexts(
                ratingAndState: NSAttributedString(attributedString: start.text),
                label: NSAttributedString(attributedString: end.text), labelWidth: end.text.size().width)
        }
    }

    private static func fitting(_ key: Key) -> CellTexts {
        let whole = ends(key, key.label, isShort: false)
        guard let lineWidth = key.lineWidth, whole.width > lineWidth else {
            return whole.texts
        }
        /// Both with spaces that are only as much narrower as necessary. Nil if they have no room.
        func fit(_ label: LabelInCaption?, spacesNarrowerUpTo limit: CGFloat) -> CellTexts? {
            var change: CGFloat = 0
            while change <= limit {
                let ends = ends(key, label, isShort: true, narrowerBy: change)
                let excess = ends.width - lineWidth
                guard excess > 0 else {
                    return ends.texts
                }
                // Measured again, because some scripts lose room of their own beside such a space.
                change += excess / CGFloat(max(ends.spaceCount, 1)) + 0.01
            }
            return nil
        }
        if let texts = fit(key.label, spacesNarrowerUpTo: narrower) {
            return texts
        }
        // The name has at most 50 characters, and each result is kept.
        for count in (1..<max(key.label?.name.count ?? 1, 1)).reversed() {
            if let texts = fit(key.label?.shortened(to: count), spacesNarrowerUpTo: narrower) {
                return texts
            }
        }
        // "O…" is wider than "OK".
        let narrowest = [key.label, key.label?.shortened(to: 1)].min {
            ends(key, $0, isShort: true).width < ends(key, $1, isShort: true).width
        } ?? nil
        if let texts = fit(narrowest, spacesNarrowerUpTo: gone) {
            return texts
        }
        // Where even that wouldn't show all of the state, the rest stays easier to read.
        var cutOff = ends(key, narrowest, isShort: true, narrowerBy: narrower)
        for count in (1..<max(key.detail.count, 1)).reversed() where cutOff.width > lineWidth {
            cutOff = ends(key, narrowest, state: key.detail.prefix(count) + "…", isShort: true, narrowerBy: narrower)
        }
        return cutOff.texts
    }

    /// - Parameters:
    ///   - label: The one of the key, or with less of its name.
    ///   - state: With fewer letters, or nil for all of it.
    ///   - isShort: Whether the rating has as little room as in the filmstrip.
    private static func ends(
        _ key: Key, _ label: LabelInCaption?, state: String? = nil, isShort: Bool, narrowerBy change: CGFloat = 0
    ) -> Ends {
        let color = key.fill == .blue ? NSColor.alternateSelectedControlTextColor : .labelColor
        let start = CaptionLine(color: color, key.role, spacesNarrowerBy: change)
        let end = CaptionLine(color: color, key.role, alignment: .right, spacesNarrowerBy: change)
        // One star is narrower than a star with the number, which only the filmstrip has.
        start.addRating(
            key.rating, hasNumber: key.layout == .filmstrip || isShort && key.rating != .stars(.one), hasWord: !isShort)
        if !key.detail.isEmpty {
            start.addState(state ?? key.detail)
        }
        if let label {
            // Only the dot has the label's color. On blue, a white edge keeps it apart, also a blue one. A
            // negative width, in percent of the font size, means edge and filling.
            end.add("●", key.fill == .blue
                ? [.foregroundColor: label.label.nsColor, .strokeColor: color, .strokeWidth: -12]
                : [.foregroundColor: label.label.nsColor])
            end.addSpace()
            end.add(label.name)
        } else if start.text.length == 0, key.fill != .none {
            // An empty line that is filled could pass for a part of the photo.
            start.add("▲")
        }
        let hasBoth = start.text.length > 0 && end.text.length > 0
        return Ends(start: start, end: end, gap: hasBoth ? gap - change : 0)
    }
}

/// The texts of one kind of line, each put together once. While the user scrolls, all cells take
/// them from here, and nothing is measured again.
struct CaptionCache<Key: Hashable, Text> {
    /// There are fewer combinations of ratings, labels, states and so on at any one width. But
    /// lines in which something may have to give way are kept for each width, and a window can
    /// have any.
    static var limit: Int { 1_000 }

    private var texts: [Key: Text] = [:]

    var count: Int { texts.count }

    mutating func text(for key: Key, _ make: () -> Text) -> Text {
        if let text = texts[key] {
            return text
        }
        let text = make()
        if texts.count >= Self.limit {
            // Those in view are made again when they are needed.
            texts.removeAll(keepingCapacity: true)
        }
        texts[key] = text
        return text
    }
}

/// A color label as the line below a photo names it.
struct LabelInCaption: Hashable {
    let label: ChidoriDomain.Label
    var name: String
    /// Whether the name is one of the user's own, which can be long.
    let isOwn: Bool

    init(_ label: ChidoriDomain.Label, _ text: ColorLabelText) {
        self.label = label
        name = text.name(for: label)
        isOwn = text.names[label] != nil
    }

    /// With only the first letters of the name.
    func shortened(to count: Int) -> LabelInCaption {
        var label = self
        label.name = name.prefix(count).trimmingCharacters(in: .whitespaces) + "…"
        return label
    }
}

/// Puts one end of the line below a photo together.
@MainActor
final class CaptionLine {
    let text = NSMutableAttributedString()
    private let color: NSColor
    private let attributes: [NSAttributedString.Key: Any]
    private let role: TextRole
    private let spaceAttributes: [NSAttributedString.Key: Any]
    /// How many spaces there are between the parts.
    private(set) var spaceCount = 0

    /// - Parameters:
    ///   - role: How large the text is.
    ///   - change: How many points narrower than usual each space between the parts is.
    ///
    /// The system's secondary color would have a contrast of only 4:1 on white, too
    /// little for small text. The size already sets the line back behind the name.
    init(
        color: NSColor, _ role: TextRole, alignment: NSTextAlignment = .left, spacesNarrowerBy change: CGFloat = 0
    ) {
        self.color = color
        self.role = role
        // A text with attributes ignores the alignment and line break mode of the
        // text field that shows it.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        attributes = [
            .font: NSFont.role(role),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        spaceAttributes = change > 0 ? [.kern: -change] : [:]
    }

    func add(_ string: String, _ changes: [NSAttributedString.Key: Any] = [:]) {
        text.append(NSAttributedString(
            string: string, attributes: attributes.merging(changes) { _, new in new }))
    }

    /// The space between two parts, or between a dot and what belongs to it.
    func addSpace() {
        add(" ", spaceAttributes)
        spaceCount += 1
    }

    /// The same as `add`, with a space between it and what is there already.
    func addPart(_ string: String, _ changes: [NSAttributedString.Key: Any] = [:]) {
        if text.length > 0 { addSpace() }
        add(string, changes)
    }

    /// With a dot between it and what is there already.
    func addState(_ state: String) {
        if text.length > 0 {
            addPart("·")
            addSpace()
        }
        add(state)
    }

    /// Stars, or the symbol for rejected.
    ///
    /// - Parameters:
    ///   - hasNumber: Whether there is only room for the number of stars.
    ///   - hasWord: Whether there is room for the word "Rejected" as well.
    func addRating(_ rating: Rating, hasNumber: Bool, hasWord: Bool) {
        switch rating {
        case .unrated:
            break
        case .stars(let stars) where hasNumber:
            // In the grid as close as the stars are.
            addPart("★", role == .smallest ? [:] : [.kern: -1])
            add(String(RatingText.short(stars).dropFirst()))
        case .stars(let stars):
            // Closer together, so that five of them have room beside most labels below the smallest photo.
            addPart(String(RatingText.stars(stars).dropLast()), [.kern: -1.5])
            add("★")
        case .rejected:
            add(role == .smallest ? .rejectedInSmallestText : .rejectedInText)
            if hasWord { add(" \(RatingText.name(for: rating))") }
        }
    }

    /// A picture that stands in the text like a letter. Texts don't give
    /// pictures their color, so this one fills itself, and does so again
    /// after a change between light and dark.
    func add(_ symbol: PlaceholderSymbol) {
        guard let image = symbol.image else {
            return
        }
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: image.size, flipped: false) { [color] area in
            image.draw(in: area)
            color.set()
            area.fill(using: .sourceAtop)
            return true
        }
        attachment.bounds = NSRect(origin: NSPoint(x: 0, y: -1), size: image.size)
        let mark = NSMutableAttributedString(attachment: attachment)
        mark.addAttributes(attributes, range: NSRange(location: 0, length: mark.length))
        text.append(mark)
    }
}
