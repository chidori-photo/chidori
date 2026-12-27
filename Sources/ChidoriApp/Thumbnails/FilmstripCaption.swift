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
    private struct Key: Hashable {
        let detail: String
        let label: LabelInCaption?
        let rating: Rating
        let isActive: Bool
    }

    private static var made = CaptionCache<Key>()

    /// - Parameter isActive: Whether the line is filled, as below the active photo.
    static func text(
        detail: String, label: LabelInCaption?, rating: Rating, isActive: Bool
    ) -> NSAttributedString {
        made.text(for: Key(detail: detail, label: label, rating: rating, isActive: isActive)) {
            LabelInCaption.fitting(label) {
                make(Key(detail: detail, label: $0, rating: rating, isActive: isActive))
            }
        }
    }

    private static func make(_ key: Key) -> NSAttributedString {
        let color = key.isActive ? NSColor.alternateSelectedControlTextColor : .labelColor
        let line = CaptionLine(color: color)
        line.addRating(key.rating, isShort: true, isAlone: key.label == nil)
        if let label = key.label {
            // On the fill, a white edge keeps the dot apart, also a blue one. A
            // negative width, in percent of the font size, means edge and filling.
            line.addPart("●", key.isActive
                ? [.foregroundColor: label.label.nsColor, .strokeColor: color, .strokeWidth: -12]
                : [.foregroundColor: label.label.nsColor])
            line.add(" \(label.name)")
        }
        if !key.detail.isEmpty {
            line.addPart(key.detail, after: key.label == nil && key.rating == .unrated ? " " : " · ")
        }
        if line.text.length == 0, key.isActive {
            // An empty line that is filled could pass for a part of the photo.
            line.add("▲")
        }
        return line.text
    }
}
