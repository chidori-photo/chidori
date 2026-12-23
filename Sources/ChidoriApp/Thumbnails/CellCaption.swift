import AppKit
import ChidoriDomain

/// The line below a photo's name: a dot in the label's color, the label's name,
/// and then the state.
///
/// The dot is a character of the text, so it always stays next to the name and
/// needs no view of its own. Each text is put together once, and all cells share
/// it: there are only a few labels and states.
@MainActor
enum CellCaption {
    private struct Key: Hashable {
        let detail: String
        let label: ChidoriDomain.Label?
    }

    private static var made: [Key: NSAttributedString] = [:]

    static func text(detail: String, label: ChidoriDomain.Label?) -> NSAttributedString {
        let key = Key(detail: detail, label: label)
        if let text = made[key] {
            return text
        }
        let text = make(detail: detail, label: label)
        made[key] = text
        return text
    }

    private static func make(detail: String, label: ChidoriDomain.Label?) -> NSAttributedString {
        // A text with attributes ignores the alignment and line break mode of the
        // text field that shows it.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        // The system's secondary color would have a contrast of only 4:1 on white, too
        // little for small text. The size already sets it back behind the name. Only
        // the dot has the label's color.
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let words = NSAttributedString(
            string: ColorLabelText.caption(detail: detail, label: label), attributes: attributes)
        guard let label else {
            return words
        }
        attributes[.foregroundColor] = label.nsColor
        let text = NSMutableAttributedString(string: "● ", attributes: attributes)
        text.append(words)
        return text
    }
}
