import AppKit
import SwiftUI

/// What a text is for, which decides its size. DESIGN.md has the list, and no view names a size of
/// its own.
///
/// SwiftUI and AppKit have a type each for fonts. Both get the same names here, so that
/// `.font(.role(.small))` in a SwiftUI view and `field.font = .role(.small)` in an AppKit one look
/// the same. They are made from macOS's own text styles, which know the right spacing for each size.
enum TextRole: CaseIterable {
    /// Screens that stand in place of the library, such as at the start, and sections of the statistics. 17 points, semibold.
    case title
    /// Sections and sheets. 13 points, bold as macOS draws its headline.
    case heading
    /// Names, lists and menus. 13 points. A view that names no role has this size anyway.
    case text
    /// Notes, messages and toolbars. 12 points.
    case explanation
    /// The line below a photo in the grid, the length of a video there, counts and details in lists. 11 points.
    case small
    /// The line below a photo in the filmstrip, and the length of a video there. 10 points: nothing may be smaller.
    case smallest
}

extension Font {
    static func role(_ role: TextRole) -> Font {
        switch role {
        case .title: .title2.weight(.semibold)
        case .heading: .headline
        case .text: .body
        case .explanation: .callout
        case .small: .subheadline
        case .smallest: .caption
        }
    }
}

extension NSFont {
    static func role(_ role: TextRole) -> NSFont {
        switch role {
        case .title: .systemFont(ofSize: preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
        case .heading: .preferredFont(forTextStyle: .headline)
        case .text: .preferredFont(forTextStyle: .body)
        case .explanation: .preferredFont(forTextStyle: .callout)
        case .small: .preferredFont(forTextStyle: .subheadline)
        case .smallest: .preferredFont(forTextStyle: .caption1)
        }
    }
}
