import AppKit
import ChidoriDomain

/// The only line below a photo in the filmstrip, which has no names: the rating as a
/// star and a number, a dot in the label's color with the label's name, and then the state.
///
/// The badge over its thumbnail tells a video from a photo, so it takes no room here.
///
/// Like `CellCaption`, it puts each text together once, and all cells share it.
@MainActor
enum FilmstripCaption {
    /// What is behind the line: nothing, or the color of the selection below the active photo.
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
        let fill: Fill
        /// How much room the line has. Only for an own name before a state, because everything
        /// else looks the same at every width.
        let lineWidth: CGFloat?
    }

    private static let role = TextRole.smallest
    private static var made = CaptionCache<Key>()

    /// - Parameter lineWidth: How much room the text has.
    static func text(
        detail: String, label: LabelInCaption?, rating: Rating, fill: Fill, lineWidth: CGFloat
    ) -> NSAttributedString {
        let key = Key(
            detail: detail, label: label, rating: rating, fill: fill,
            lineWidth: label?.isOwn == true && !detail.isEmpty ? lineWidth : nil)
        return made.text(for: key) { fitting(key) }
    }

    /// The line with as much of the name as leaves room for the state after it.
    ///
    /// Where even the word for the label's color takes room from the state, as in the smallest
    /// filmstrip, the name gets no more room than that word. Its first letter always stays, because
    /// a label is never shown as color alone. The tooltip and VoiceOver have the whole name.
    private static func fitting(_ key: Key) -> NSAttributedString {
        guard var label = key.label, let lineWidth = key.lineWidth else {
            return make(key, key.label)
        }
        label.name = ColorLabelText.color(of: label.label)
        let room = max(lineWidth, make(key, label).size().width)
        var line = make(key, key.label)
        // The name has at most 50 characters, and each result is kept.
        for count in (1..<max(key.label?.name.count ?? 1, 1)).reversed() where line.size().width > room {
            line = make(key, key.label?.shortened(to: count))
        }
        return line
    }

    /// - Parameter label: The one of the key, or with another name.
    private static func make(_ key: Key, _ label: LabelInCaption?) -> NSAttributedString {
        let color = key.fill == .blue ? NSColor.alternateSelectedControlTextColor : .labelColor
        let line = CaptionLine(color: color, role)
        line.addRating(key.rating, isShort: true, isAlone: label == nil)
        if let label {
            // On blue, a white edge keeps the dot apart, also a blue one. A negative
            // width, in percent of the font size, means edge and filling.
            line.addPart("●", key.fill == .blue
                ? [.foregroundColor: label.label.nsColor, .strokeColor: color, .strokeWidth: -12]
                : [.foregroundColor: label.label.nsColor])
            line.addSpace()
            line.add(label.name)
        }
        if !key.detail.isEmpty {
            line.addState(key.detail)
        }
        if line.text.length == 0, key.fill != .none {
            // An empty line that is filled could pass for a part of the photo.
            line.add("▲")
        }
        return line.text
    }
}
