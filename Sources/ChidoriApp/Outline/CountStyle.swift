import AppKit

/// How the number of photos at the end of a row looks, in the folder tree and in the Keyword List.
@MainActor
enum CountStyle {
    /// Digits of the same width, so that a new number doesn't shake.
    static var font: NSFont { .monospacedDigitSystemFont(ofSize: NSFont.role(.small).pointSize, weight: .regular) }

    /// The widths of numbers with one digit, with two, and so on.
    private static var widths: [CGFloat] = []

    /// How wide a number is. All digits have the same width, so only their number counts.
    static func width(of number: Int) -> CGFloat {
        var (digits, rest) = (1, number)
        while rest >= 10 { (digits, rest) = (digits + 1, rest / 10) }
        while widths.count < digits {
            let example = Int(String(repeating: "1", count: widths.count + 1)) ?? 0
            widths.append(NameWidth.width(of: example.formatted(), font: font))
        }
        return widths[digits - 1]
    }

    /// Whether the user turned on Increase Contrast. A function, so that a test can turn it on
    /// or off.
    static var increasesContrast: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// Ask again when the user turns Increase Contrast on or off. The number is as strong as the
    /// name then.
    ///
    /// - Parameter isHighlighted: Whether the row has the strong color of a selected one behind
    ///   it, where gray would be hard to read.
    static func color(isHighlighted: Bool) -> NSColor {
        if isHighlighted {
            .alternateSelectedControlTextColor
        } else {
            increasesContrast() ? .labelColor : gray
        }
    }

    /// Dark enough for small text, unlike the secondary color, which has a contrast of only
    /// 3.9:1. macOS asks for it again when the appearance changes.
    private static let gray = NSColor(name: nil) { appearance in
        var color = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.usingColorSpace(.sRGB) ?? color
        }
        return color.withAlphaComponent(0.65)
    }
}
