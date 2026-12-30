import SwiftUI

/// The sections at one side of the window, one below the other, with lines between them that the user can
/// drag. Each scrolls by itself.
///
/// It knows nothing of what is in them. `content` has one view for each of `sections`, in the same order,
/// and each draws its heading (`SectionHeading`) and the hairline above it.
struct SectionStack<Content: View>: View {
    let division: SectionDivision
    let sections: [ShownSection]
    @ViewBuilder let content: Content

    var body: some View {
        SectionLayout(sections: sections, places: division.places) {
            content
            // The last ones lie over the others.
            ForEach(ShownSections(sections: sections, height: 0).lines, id: \.self) { section in
                SectionEdge(division: division, section: section)
            }
        }
        .coordinateSpace(.named(SectionEdgeMetrics.space))
        .modifier(SectionsLaidOut(division: division, sections: sections))
    }
}

// These two aren't in the generic type: SwiftUI can call their closures on another thread, and Swift warns
// that they would take `Content` there.

/// Over the line above a section, which it tells the division the place of.
private struct SectionEdge: View {
    let division: SectionDivision
    let section: SectionShare

    var body: some View {
        PaneEdge(height: division.line(above: section), label: "\(section.name) size")
            .frame(height: SectionEdgeMetrics.above + 1 + SectionEdgeMetrics.below)
            .onGeometryChange(for: Double?.self) {
                $0.bounds(of: .named(SectionEdgeMetrics.space)).map { $0.maxY - SectionEdgeMetrics.above }
            } action: { place in
                if let place { division.lineWasLaidOut(above: section, at: place) }
            }
    }
}

/// Tells the division which sections there are and how high they are together.
private struct SectionsLaidOut: ViewModifier {
    let division: SectionDivision
    let sections: [ShownSection]

    func body(content: Content) -> some View {
        content.onGeometryChange(for: ShownSections.self) {
            ShownSections(sections: sections, height: $0.size.height)
        } action: {
            division.shown = $0
        }
    }
}

/// How far the edge reaches beyond the line, so that it is easy to hit. Beside the view, because a generic
/// type can't store static values.
enum SectionEdgeMetrics {
    static let above = 3.0
    static let below = 4.0
    fileprivate static let space = "sections"
}

/// Puts the sections below each other, and an edge over each line that can be dragged.
///
/// A `Layout` and not a `GeometryReader`: that one would make the lists again whenever the window changes
/// its height, and there can be thousands of rows.
struct SectionLayout: Layout {
    let sections: [ShownSection]
    /// Where lines are that don't move by themselves.
    var places: [SectionShare: Double] = [:]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let shown = ShownSections(sections: sections, height: bounds.height)
        let rule = shown.heights
        let heights = rule.heights(places: shown.indexed(places)) { index in
            // A list that is offered endless height tells how much its rows need.
            sections[index].share.followsRows
                ? subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: .infinity)).height
                : .infinity
        }
        func place(_ index: Int, from y: Double, height: Double) {
            subviews[index].place(
                at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
        }
        var y = bounds.minY
        var tops: [Double] = []
        for (index, height) in heights.enumerated() {
            place(index, from: y, height: height)
            tops.append(y)
            y += height
        }
        for (index, line) in zip(subviews.indices.dropFirst(sections.count), rule.lines) {
            place(
                index, from: tops[line] - SectionEdgeMetrics.above,
                height: SectionEdgeMetrics.above + 1 + SectionEdgeMetrics.below)
        }
    }
}

#if DEBUG
private let previewShares = ["One", "Two", "Three"].map {
    SectionShare(name: $0, key: $0, closedHeight: 1 + SectionHeadingMetrics.height, leastHeight: 100)
}

/// Drag the lines. The middle section is closed at first.
#Preview("Three sections") {
    @Previewable @State var isOpen = false
    @Previewable @State var division = SectionDivision(previewShares, defaults: nil)
    SectionStack(
        division: division, sections: previewShares.map { ShownSection(share: $0, isOpen: $0.name != "Two" || isOpen) }
    ) {
        ForEach(previewShares, id: \.self) { share in
            VStack(spacing: 0) {
                Divider()
                SectionHeading(title: share.name, isOpen: share.name == "Two" ? $isOpen : nil)
                Spacer(minLength: 0)
            }
        }
    }
    .frame(width: 260, height: 500)
}
#endif
