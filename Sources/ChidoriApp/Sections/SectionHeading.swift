import SwiftUI

/// The heading of a section in a list at the side of the window: its name, a triangle if the section
/// can be closed, and room for a button at its end.
///
/// It knows nothing of what is in the section, so that all of them look the same.
///
/// `Accessory` stands for whatever view the button is. `@ViewBuilder` lets the caller write it in
/// braces, as in the views of SwiftUI.
struct SectionHeading<Accessory: View>: View {
    let title: String
    /// Whether the section is open, or nil for one that always is.
    var isOpen: Binding<Bool>?
    /// What is in the section, for as long as it is closed.
    var summary: SectionSummary?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 0) {
            name
                .padding(.leading, SectionHeadingMetrics.inset + SectionHeadingMetrics.triangle)
                .padding(.trailing, SectionHeadingMetrics.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay { isOpen.map(triangle) }
            accessory
                .padding(.trailing, 8)
        }
        // Nearer to what is in the section than to what is above it.
        .padding(.top, SectionHeadingMetrics.moreAbove)
        .frame(height: SectionHeadingMetrics.height)
    }

    private var name: some View {
        let summary = isOpen?.wrappedValue == false ? summary : nil
        let title = Text(title).font(.role(.heading))
        return (summary.map { Text("\(title) · \($0.text)") } ?? title)
            .font(.role(.text))
            // macOS would draw it gray in a sidebar's list, too pale to read.
            .foregroundStyle(Color.primary)
            // A long name is cut off at its end, and never goes to a second line.
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityLabel([self.title, summary?.spokenText].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
    }

    /// A button over the whole heading and not around its text: VoiceOver would then read only the
    /// button and find no heading.
    private func triangle(_ isOpen: Binding<Bool>) -> some View {
        Button {
            isOpen.wrappedValue.toggle()
        } label: {
            Image(systemName: isOpen.wrappedValue ? "chevron.down" : "chevron.right")
                .imageScale(.small)
                .font(.role(.small))
                .frame(width: 14)
                .padding(.leading, SectionHeadingMetrics.inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isOpen.wrappedValue ? "" : summary?.tooltip ?? "")
        .accessibilityLabel("\(isOpen.wrappedValue ? "Hide" : "Show") \(title)")
    }
}

extension SectionHeading where Accessory == EmptyView {
    /// Without a button at its end.
    init(title: String, isOpen: Binding<Bool>? = nil) {
        self.init(title: title, isOpen: isOpen) { EmptyView() }
    }
}

/// What the heading of a closed section says about it.
struct SectionSummary: Equatable {
    /// After the name of the section.
    let text: String
    /// The same for VoiceOver.
    let spokenText: String
    /// The whole text, which a narrow heading cuts off.
    let tooltip: String
}

/// Beside the view, because a generic type can't store static values.
enum SectionHeadingMetrics {
    static let height: Double = 26
    /// How much more space there is above the name than below it.
    static let moreAbove: Double = 4
    /// Before the triangle, and after the name.
    static let inset: Double = 10
    /// For the triangle, with the gap before the name. Kept free where there is none, so that all
    /// names begin at the same place.
    static let triangle: Double = 18
}

#if DEBUG
#Preview("Headings of sections") {
    VStack(spacing: 0) {
        SectionHeading(title: "Folders")
        SectionHeading(title: "Collections", isOpen: .constant(true)) { Image(systemName: "plus") }
        SectionHeading(
            title: "Collections", isOpen: .constant(false), summary: CollectionText.openInside("Italy")
        ) { Image(systemName: "plus") }
    }
    .frame(width: 260)
}
#endif
