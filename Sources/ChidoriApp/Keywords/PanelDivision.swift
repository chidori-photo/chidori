import SwiftUI

/// Divides the right panel between the sections about the photos, above, and the Keyword List.
///
/// Neither height depends on what is in the sections, only on which are open. Otherwise a keyword
/// more on the photos would move the rows of the list, and a second click at the same place would
/// be on another keyword.
///
/// A `Layout` and not a `GeometryReader`: that one would make both lists again whenever the
/// window changes its height, and there can be thousands of rows.
struct PanelDivision: Layout {
    /// Whether a section above the Keyword List is open.
    let isAboveOpen: Bool
    let isListOpen: Bool

    /// The room for the heading of a closed section, with the space around it.
    static let headingHeight: CGFloat = 30
    private static let headingsAbove: CGFloat = 2

    /// How high the Keyword List is, with its heading. It gets half of the panel, or all that the
    /// headings leave if nothing else is open.
    static func listHeight(in height: CGFloat, isAboveOpen: Bool, isListOpen: Bool) -> CGFloat {
        guard isListOpen else {
            return min(headingHeight, height)
        }
        // On whole points, so that no text is blurred.
        return (isAboveOpen ? height / 2 : max(height / 2, height - headingsAbove * headingHeight)).rounded()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let listHeight = Self.listHeight(in: bounds.height, isAboveOpen: isAboveOpen, isListOpen: isListOpen)
        let above = ProposedViewSize(width: bounds.width, height: bounds.height - listHeight)
        subviews[0].place(at: bounds.origin, proposal: above)
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - listHeight),
            proposal: ProposedViewSize(width: bounds.width, height: listHeight))
    }
}
