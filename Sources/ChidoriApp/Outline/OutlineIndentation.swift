import AppKit

/// How far each level of a list at the side of the window is indented. Deep folders are the normal case,
/// and with the full step, nothing would be left of their names.
///
/// It is about numbers alone, so any list with levels can use it.
enum OutlineIndentation {
    /// From the usual step to the smallest one that still shows what is inside what.
    static let steps: [CGFloat] = [OutlinePresentationMetrics.indentationPerLevel, 10, 8, 6, 5]
    /// What the name in the deepest row should have, about ten letters.
    static let roomForName: CGFloat = 80
    /// Up to this many levels keep the usual step at any width: less would hardly give their names more room.
    static let shallowDepth = 3

    /// The largest step that leaves the deepest row enough room for its name, or else the smallest one. All
    /// rows of a list have the same, or the levels wouldn't line up.
    ///
    /// - Parameters:
    ///   - width: What a row has for its indentation, its name and what stands at its end.
    ///   - depth: How many levels the deepest row is below the first one.
    ///   - roomAtEnd: What stands at the end of a row needs this much, such as the number of photos.
    static func step(width: CGFloat, depth: Int, roomAtEnd: CGFloat) -> CGFloat {
        guard depth > shallowDepth else {
            return steps[0]
        }
        return steps.first { width - roomAtEnd - CGFloat(depth) * $0 >= roomForName } ?? steps[steps.count - 1]
    }

    /// The step for a list, and what its longest name needs with its indentation and what stands after it.
    /// Where that is more than `width`, the names scroll sideways.
    ///
    /// - Parameters:
    ///   - names: What the longest name of each level needs, with what stands at the end of its row.
    ///   - farthest: No row is indented further than this.
    static func fit(
        names: [CGFloat], width: CGFloat, roomAtEnd: CGFloat, farthest: CGFloat = .infinity
    ) -> (step: CGFloat, needed: CGFloat) {
        let step = step(width: width, depth: names.count - 1, roomAtEnd: roomAtEnd)
        let needed = names.enumerated().map { level, name in min(CGFloat(level) * step, farthest) + name }.max()
        return (step, needed ?? 0)
    }
}

/// How wide names are, for tens of thousands of them at once.
///
/// Asking AppKit takes several microseconds for each name. This adds up the widths of its letters
/// instead, each of which AppKit measures once. The result can be wrong by a few points, because
/// some pairs of letters are drawn closer together.
@MainActor
enum NameWidth {
    /// The first 128 letters of Unicode, which most names consist of. 0 for those not measured yet.
    private static var latin = [CGFloat](repeating: 0, count: 128)
    private static var others: [UInt32: CGFloat] = [:]

    static func of(_ name: String) -> CGFloat {
        var width: CGFloat = 0
        for letter in name.unicodeScalars {
            var value = letter.value
            if value < 128 {
                if latin[Int(value)] == 0 { latin[Int(value)] = measure(letter) }
                width += latin[Int(value)]
                continue
            }
            // Chinese characters all have the same width, and there are tens of thousands.
            if 0x4E00...0x9FFF ~= value { value = 0x4E00 }
            if let known = others[value] {
                width += known
            } else {
                let measured = measure(letter)
                others[value] = measured
                width += measured
            }
        }
        return width
    }

    private static func measure(_ letter: Unicode.Scalar) -> CGFloat {
        switch letter.properties.generalCategory {
        // They are drawn over the letter before them, as in names from a Mac: か and then the two dots of が.
        case .nonspacingMark, .enclosingMark, .format, .control: 0
        default: width(of: String(letter), font: .role(.text))
        }
    }

    static func width(of text: String, font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
}
