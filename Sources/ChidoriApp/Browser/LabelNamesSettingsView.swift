import SwiftUI
import ChidoriDomain

/// The part of the Settings window for the user's names of the color labels.
struct LabelNamesSettingsView: View {
    let model: AppModel
    /// The label whose field has the keyboard.
    @FocusState private var edited: ChidoriDomain.Label?
    /// Whether the window is the one that the user works in.
    @Environment(\.appearsActive) private var isActive

    var body: some View {
        Section("Color Labels") {
            ForEach(ChidoriDomain.Label.allCases, id: \.self) { label in
                row(label)
            }
            Text("On the right, type names of your own, such as “To print”. The line below a photo, menus and the filter then use them. Without one, a label is called by its color.")
                .font(.role(.smallest))
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!model.isCatalogOpen)
        .onChange(of: edited) { left, _ in
            if let left {
                model.saveLabelName(left)
            }
        }
        // A field keeps the keyboard while the user looks at the photos, and closing the window
        // takes it from none. This is false in both cases.
        .onChange(of: isActive) {
            if !isActive {
                model.saveTypedLabelNames()
            }
        }
        .onDisappear(perform: model.saveTypedLabelNames)
    }

    @ViewBuilder
    private func row(_ label: ChidoriDomain.Label) -> some View {
        let color = ColorLabelText.color(of: label)
        VStack(alignment: .leading, spacing: 4) {
            // The color itself is the hint in an empty field, because the label is called that.
            TextField(text: Binding(
                get: { model.labelNaming.fieldText(for: label) },
                set: { model.labelNaming.type($0, for: label) }
            ), prompt: Text(color)) {
                Label {
                    Text(color)
                } icon: {
                    Image(nsImage: label.swatch(called: ""))
                        .accessibilityHidden(true)
                }
            }
            .focused($edited, equals: label)
            .onSubmit { model.saveLabelName(label, isAgain: true) }
            .accessibilityLabel("Name of the \(color.lowercased()) label")
            if let problem = model.labelNaming.problem(with: label) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityHidden(true)
                    Text(problem)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

#if DEBUG
#Preview("Names of the color labels") {
    let model = PreviewFixtures.makeModel()
    model.labelNaming.show(PreviewFixtures.ownLabelText.names)
    model.labelNaming.type("Red", for: .purple)
    model.saveLabelName(.purple)
    return Form { LabelNamesSettingsView(model: model) }
        .formStyle(.grouped)
        .frame(width: 420)
}
#endif
