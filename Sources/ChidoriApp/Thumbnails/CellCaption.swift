import AppKit
import ChidoriDomain

/// The line below a photo's name: the rating, a dot in the label's color, the label's name,
/// and then the state.
///
/// Stars and dot are characters of the text, so they always stay next to the name and
/// need no view of their own. Each text is put together once, and all cells share
/// it (`CaptionCache`).
///
/// A name of the user's own can be long. At the end of the line, it is cut off there. Before a
/// state, it is shortened first (`LabelInCaption`), so that a photo that is missing says so.
@MainActor
enum CellCaption {
    private struct Key: Hashable {
        let detail: String
        let label: LabelInCaption?
        let rating: Rating
    }

    private static var made = CaptionCache<Key>()

    static func text(detail: String, label: LabelInCaption?, rating: Rating) -> NSAttributedString {
        made.text(for: Key(detail: detail, label: label, rating: rating)) {
            LabelInCaption.fitting(label) { make(Key(detail: detail, label: $0, rating: rating)) }
        }
    }

    private static func make(_ key: Key) -> NSAttributedString {
        let line = CaptionLine(color: .labelColor)
        line.addRating(key.rating, isAlone: key.label == nil)
        if let label = key.label {
            // Only the dot has the label's color.
            line.addPart("●", [.foregroundColor: label.label.nsColor])
            // A color that is alone has room for the word "label".
            let isAlone = key.detail.isEmpty && key.rating == .unrated && !label.isOwn
            line.add(isAlone ? " \(label.name) label" : " \(label.name)")
            if !key.detail.isEmpty {
                line.add(" · \(key.detail)")
            }
        } else if !key.detail.isEmpty {
            line.addPart(key.detail, after: " · ")
        }
        return line.text
    }
}

/// The texts of one kind of line, each put together once. While the user scrolls, all cells take
/// them from here, and nothing is measured again.
struct CaptionCache<Key: Hashable> {
    /// There are fewer combinations of ratings, labels, states and so on at any one width. But a
    /// long name before a state looks different at each width, and a window can have any.
    static var limit: Int { 1_000 }

    private var texts: [Key: NSAttributedString] = [:]

    var count: Int { texts.count }

    mutating func text(for key: Key, _ make: () -> NSAttributedString) -> NSAttributedString {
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
    /// How wide the line is. Only for an own name before a state, because everything else looks the
    /// same at every width.
    let lineWidth: CGFloat?

    init(_ label: ChidoriDomain.Label, _ text: ColorLabelText, before detail: String, lineWidth: CGFloat) {
        self.label = label
        name = text.name(for: label)
        isOwn = text.names[label] != nil
        self.lineWidth = isOwn && !detail.isEmpty ? lineWidth.rounded(.down) : nil
    }

    /// The line with as much of the name as leaves room for the state after it.
    ///
    /// Where even the word for the label's color takes room from the state, as in the smallest
    /// filmstrip, the name gets no more room than that word. Its first letter always stays, because
    /// a label is never shown as color alone. The tooltip and VoiceOver have the whole name.
    @MainActor
    static func fitting(
        _ label: LabelInCaption?, _ make: (LabelInCaption?) -> NSAttributedString
    ) -> NSAttributedString {
        guard var label, let lineWidth = label.lineWidth else {
            return make(label)
        }
        let name = Array(label.name)
        label.name = ColorLabelText.color(of: label.label)
        let room = width(of: label.name) + max(lineWidth - make(label).size().width, 0)
        label.name = String(name)
        // The name has at most 50 characters, and each result is kept.
        var count = name.count
        while count > 1, width(of: label.name) > room {
            count -= 1
            label.name = String(name.prefix(count)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return make(label)
    }

    @MainActor
    private static func width(of text: String) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: CaptionLine.font]).size().width
    }
}

/// Puts the line below a photo together, in the grid and in the filmstrip.
@MainActor
final class CaptionLine {
    static var font: NSFont { .preferredFont(forTextStyle: .caption1) }

    let text = NSMutableAttributedString()
    private let color: NSColor
    private let attributes: [NSAttributedString.Key: Any]

    /// The system's secondary color would have a contrast of only 4:1 on white, too
    /// little for small text. The size already sets the line back behind the name.
    init(color: NSColor) {
        self.color = color
        // A text with attributes ignores the alignment and line break mode of the
        // text field that shows it.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        attributes = [
            .font: Self.font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
    }

    func add(_ string: String, _ changes: [NSAttributedString.Key: Any] = [:]) {
        text.append(NSAttributedString(
            string: string, attributes: attributes.merging(changes) { _, new in new }))
    }

    /// The same, with something between it and what is there already.
    func addPart(_ string: String, _ changes: [NSAttributedString.Key: Any] = [:], after separator: String = " ") {
        if text.length > 0 { add(separator) }
        add(string, changes)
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
            addPart(RatingText.short(stars))
        case .stars(let stars):
            // Closer together, so that five of them and "Purple" fit below the smallest photo.
            addPart(String(RatingText.stars(stars).dropLast()), [.kern: -1.5])
            add("★")
        case .rejected:
            if text.length > 0 { add(" ") }
            add(.rejectedInText)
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
