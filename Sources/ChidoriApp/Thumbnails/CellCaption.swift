import AppKit
import ChidoriDomain

/// The line below a photo's name: the rating, a dot in the label's color, the label's name,
/// and then the state.
///
/// Stars and dot are characters of the text, so they always stay next to the name and
/// need no view of their own. Each text is put together once, and all cells share
/// it (`CaptionCache`): there are only a few ratings, labels and states.
@MainActor
enum CellCaption {
    private struct Key: Hashable {
        let detail: String
        let label: ChidoriDomain.Label?
        let rating: Rating
    }

    private static var made = CaptionCache<Key>()

    static func text(detail: String, label: ChidoriDomain.Label?, rating: Rating) -> NSAttributedString {
        let key = Key(detail: detail, label: label, rating: rating)
        return made.text(for: key) { make(key) }
    }

    private static func make(_ key: Key) -> NSAttributedString {
        let line = CaptionLine(color: .labelColor)
        line.addRating(key.rating, isAlone: key.label == nil)
        if let label = key.label {
            // Only the dot has the label's color.
            line.addPart("● ", [.foregroundColor: label.nsColor])
            line.add([
                key.detail.isEmpty && key.rating == .unrated
                    ? ColorLabelText.colors.labelText(for: label) : ColorLabelText.colors.name(for: label),
                key.detail,
            ].filter { !$0.isEmpty }.joined(separator: " · "))
        } else if !key.detail.isEmpty {
            line.addPart(key.detail, after: " · ")
        }
        return line.text
    }
}

/// The texts of one kind of line, each put together once. While the user scrolls, all cells take
/// them from here.
struct CaptionCache<Key: Hashable> {
    static var limit: Int { 1_000 }

    private var texts: [Key: NSAttributedString] = [:]

    var count: Int { texts.count }

    mutating func text(for key: Key, _ make: () -> NSAttributedString) -> NSAttributedString {
        if let text = texts[key] {
            return text
        }
        let text = make()
        texts[key] = text
        return text
    }
}

/// Puts the line below a photo together, in the grid and in the filmstrip.
@MainActor
final class CaptionLine {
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
            .font: NSFont.preferredFont(forTextStyle: .caption1),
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
