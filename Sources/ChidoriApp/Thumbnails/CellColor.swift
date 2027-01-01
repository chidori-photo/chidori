import AppKit

/// The colors of the cells in the grid and the filmstrip.
enum CellColor {
    /// The matte around a photo. Dark enough in light mode, and light enough in dark mode, that a white
    /// or a black photo doesn't melt into it.
    static let matte = gray(light: 0.85, dark: 0.22)

    /// A large step away from the matte for each selected photo, so that one sees at a glance which ones a
    /// label or a rating goes to. The active one needs only a small further step, because it has the outline.
    /// Lighter in dark mode, and darker in light mode, where a lighter cell would take a white photo in.
    static let selected = gray(light: 0.67, dark: 0.36)
    static let active = gray(light: 0.62, dark: 0.39)

    /// The line around the active photo while the keys go elsewhere. Like the blue one, it has a contrast of
    /// at least 3:1 to the active cell.
    static let outline = gray(light: 0.3, dark: 0.75)

    /// The system's blue, or the color that the user chose instead of it. As it is, it has too little
    /// contrast to the active cell, so it is darker in light mode and lighter in dark mode.
    static let outlineWithKeys = NSColor(name: nil) { appearance in
        var color = NSColor.controlAccentColor
        appearance.performAsCurrentDrawingAppearance {
            let accent = color.usingColorSpace(.sRGB) ?? color
            let mixed = isDark(appearance)
                ? accent.blended(withFraction: 0.5, of: .white) : accent.blended(withFraction: 0.45, of: .black)
            color = mixed ?? accent
        }
        return color
    }

    /// A closure, because light and dark mode have a color each. AppKit asks it again whenever it
    /// draws with the color in another appearance.
    private static func gray(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { NSColor(white: isDark($0) ? dark : light, alpha: 1) }
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
