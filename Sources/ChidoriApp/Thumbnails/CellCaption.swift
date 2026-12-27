import AppKit
import ChidoriDomain

/// The line below a photo's name: the rating, a dot in the label's color, the label's name,
/// and then the state.
///
/// Stars and dot are characters of the text, so they always stay next to the name and
/// need no view of their own. Each text is put together once, and all cells share
/// it (`CaptionCache`).
///
/// Where that has no room, this gives way, in this order, until it fits:
/// 1. Several stars become a star with their number, and "Rejected" its symbol alone.
/// 2. The spaces between the parts get narrower, so that few names lose a letter.
/// 3. The label's name gets shorter, down to its first letter. A color without one would be a
///    label by color alone. The tooltip and VoiceOver have the whole name.
/// 4. The state is cut off, by the text field. "Missing" never comes to that, because beside a
///    single letter the spaces may get narrower still.
@MainActor
enum CellCaption {
    private struct Key: Hashable {
        let detail: String
        let label: LabelInCaption?
        let rating: Rating
        /// How much room the line has. Nil if it looks the same at every width.
        let lineWidth: CGFloat?
    }

    private static let role = TextRole.small
    /// How much narrower each space may get, of the 3.2 points that it has. Below the smallest
    /// photos, stars, "Red" and "Missing" fit with this.
    private static let narrower: CGFloat = 2.3
    /// Beside a single letter, all of it, because each dot has some room of its own. "Missing" fits
    /// with this below the smallest photo, also beside an emoji, which is wider than most letters.
    private static let gone: CGFloat = 3.2

    private static var made = CaptionCache<Key>()

    /// - Parameter lineWidth: How much room the text has.
    static func text(
        detail: String, label: LabelInCaption?, rating: Rating, lineWidth: CGFloat
    ) -> NSAttributedString {
        // A rating, a color or a state that is alone has room below every photo.
        let partCount = [rating != .unrated, label != nil, !detail.isEmpty].count(where: \.self)
        let key = Key(
            detail: detail, label: label, rating: rating,
            lineWidth: partCount > 1 || label?.isOwn == true ? lineWidth : nil)
        return made.text(for: key) { fitting(key) }
    }

    private static func fitting(_ key: Key) -> NSAttributedString {
        let whole = line(key, key.label, isShort: false).text
        guard let lineWidth = key.lineWidth, whole.size().width > lineWidth else {
            return whole
        }
        /// The line with spaces that are only as much narrower as necessary. Nil if it has no room.
        func text(_ label: LabelInCaption?, spacesNarrowerUpTo limit: CGFloat) -> NSAttributedString? {
            var change: CGFloat = 0
            while change <= limit {
                let line = line(key, label, isShort: true, narrowerBy: change)
                let excess = line.text.size().width - lineWidth
                guard excess > 0 else {
                    return line.text
                }
                // Measured again, because some scripts lose room of their own beside such a space.
                change += excess / CGFloat(max(line.spaceCount, 1)) + 0.01
            }
            return nil
        }
        if let line = text(key.label, spacesNarrowerUpTo: narrower) {
            return line
        }
        // The name has at most 50 characters, and each result is kept.
        for count in (1..<max(key.label?.name.count ?? 1, 1)).reversed() {
            if let line = text(key.label?.shortened(to: count), spacesNarrowerUpTo: narrower) {
                return line
            }
        }
        // "O…" is wider than "OK".
        let narrowest = [key.label, key.label?.shortened(to: 1)].min {
            line(key, $0, isShort: true).text.size().width < line(key, $1, isShort: true).text.size().width
        } ?? nil
        // Where even that wouldn't show all of the state, the rest stays easier to read.
        return text(narrowest, spacesNarrowerUpTo: gone)
            ?? line(key, narrowest, isShort: true, narrowerBy: narrower).text
    }

    /// - Parameters:
    ///   - label: The one of the key, or with less of its name.
    ///   - isShort: Whether the rating has as little room as in the filmstrip.
    private static func line(
        _ key: Key, _ label: LabelInCaption?, isShort: Bool, narrowerBy change: CGFloat = 0
    ) -> CaptionLine {
        let line = CaptionLine(color: .labelColor, role, spacesNarrowerBy: change)
        // One star is narrower than a star with the number.
        line.addRating(key.rating, isShort: isShort && key.rating != .stars(.one), isAlone: label == nil && !isShort)
        if let label {
            // Only the dot has the label's color.
            line.addPart("●", [.foregroundColor: label.label.nsColor])
            line.addSpace()
            // A color that is alone has room for the word "label".
            let isAlone = key.detail.isEmpty && key.rating == .unrated && !label.isOwn
            line.add(isAlone ? "\(label.name) label" : label.name)
        }
        if !key.detail.isEmpty {
            line.addState(key.detail)
        }
        return line
    }
}

/// The texts of one kind of line, each put together once. While the user scrolls, all cells take
/// them from here, and nothing is measured again.
struct CaptionCache<Key: Hashable> {
    /// There are fewer combinations of ratings, labels, states and so on at any one width. But
    /// lines in which something may have to give way are kept for each width, and a window can
    /// have any.
    static var limit: Int { 1_000 }

    private var texts: [Key: NSAttributedString] = [:]

    var count: Int { texts.count }

    mutating func text(for key: Key, _ make: () -> NSAttributedString) -> NSAttributedString {
        if let text = texts[key] {
            return text
        }
        // Not the one that was put together piece by piece: a text field makes a copy of a text that
        // could still change.
        let text = NSAttributedString(attributedString: make())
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

/// Puts the line below a photo together, in the grid and in the filmstrip.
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
    init(color: NSColor, _ role: TextRole, spacesNarrowerBy change: CGFloat = 0) {
        self.color = color
        self.role = role
        // A text with attributes ignores the alignment and line break mode of the
        // text field that shows it.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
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
    ///   - isShort: Whether there is only room for the number of stars.
    ///   - isAlone: Whether there is room for the word "Rejected" as well.
    func addRating(_ rating: Rating, isShort: Bool = false, isAlone: Bool) {
        switch rating {
        case .unrated:
            break
        case .stars(let stars) where isShort:
            // In the grid as close as the stars are.
            addPart("★", role == .smallest ? [:] : [.kern: -1])
            add(String(RatingText.short(stars).dropFirst()))
        case .stars(let stars):
            // Closer together, so that five of them have room beside most labels below the smallest photo.
            addPart(String(RatingText.stars(stars).dropLast()), [.kern: -1.5])
            add("★")
        case .rejected:
            add(role == .smallest ? .rejectedInSmallestText : .rejectedInText)
            if isAlone { add(" \(RatingText.name(for: rating))") }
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
