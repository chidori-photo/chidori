import AppKit

/// The colors of the cells in the grid and the filmstrip.
enum CellColor {
    /// The matte around a photo. Dark enough in light mode, and light enough in dark mode, that a white
    /// or a black photo doesn't melt into it.
    static let matte = gray(light: 0.85, dark: 0.22)

    /// What of a rejected or missing photo is covered, so that it recedes into its cell.
    static let dimming = matte.withAlphaComponent(0.65)

    /// A closure, because light and dark mode have a color each. AppKit asks it again whenever it
    /// draws with the color in another appearance.
    private static func gray(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        }
    }
}
