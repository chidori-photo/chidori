import AppKit
import ChidoriDomain

/// The only line below a photo in the filmstrip, which has no names: a camera for
/// a video, a dot in the label's color with the label's name, and then the state.
///
/// Only the video needs a mark of its own. The grid's names end in ".mov" or
/// ".mp4", but without a name, nothing would tell a video from a photo.
///
/// Like `CellCaption`, it puts each text together once, and all cells share it.
@MainActor
enum FilmstripCaption {
    private struct Key: Hashable {
        let detail: String
        let label: ChidoriDomain.Label?
        let isVideo: Bool
        let isActive: Bool
    }

    private static var made: [Key: NSAttributedString] = [:]

    /// - Parameter isActive: Whether the line is filled, as below the active photo.
    static func text(
        detail: String, label: ChidoriDomain.Label?, isVideo: Bool, isActive: Bool
    ) -> NSAttributedString {
        let key = Key(detail: detail, label: label, isVideo: isVideo, isActive: isActive)
        if let text = made[key] {
            return text
        }
        let text = make(key)
        made[key] = text
        return text
    }

    private static func make(_ key: Key) -> NSAttributedString {
        // A text with attributes ignores the alignment and line break mode of the
        // text field that shows it.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let color = key.isActive ? NSColor.alternateSelectedControlTextColor : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString()
        func add(_ string: String, _ changes: [NSAttributedString.Key: Any] = [:]) {
            text.append(NSAttributedString(
                string: string, attributes: attributes.merging(changes) { _, new in new }))
        }

        let words = [key.label.map(ColorLabelText.name(for:)), key.detail.isEmpty ? nil : key.detail]
            .compactMap(\.self)
            .joined(separator: " · ")
        if key.isVideo, let symbol = PlaceholderSymbol.videoInText.image {
            // A picture that stands in the text like a letter. Texts don't give
            // pictures their color, so this one fills itself, and does so again
            // after a change between light and dark.
            let camera = NSTextAttachment()
            camera.image = NSImage(size: symbol.size, flipped: false) { area in
                symbol.draw(in: area)
                color.set()
                area.fill(using: .sourceAtop)
                return true
            }
            camera.bounds = NSRect(origin: NSPoint(x: 0, y: -1), size: symbol.size)
            let mark = NSMutableAttributedString(attachment: camera)
            mark.addAttributes(attributes, range: NSRange(location: 0, length: mark.length))
            text.append(mark)
            if !words.isEmpty {
                add(" ")
            }
        }
        if let label = key.label {
            // On the fill, a white edge keeps the dot apart, also a blue one. A
            // negative width, in percent of the font size, means edge and filling.
            add("●", key.isActive
                ? [.foregroundColor: label.nsColor, .strokeColor: color, .strokeWidth: -12]
                : [.foregroundColor: label.nsColor])
            add(" ")
        }
        add(words)
        if text.length == 0, key.isActive {
            // An empty line that is filled could pass for a part of the photo.
            add("▲")
        }
        return text
    }
}
