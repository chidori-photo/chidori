import SwiftUI
import ChidoriDomain

/// Chooses how the photos are shuffled, beside the sort menu in the grid's toolbar. Its
/// title is the preset in use.
struct ShuffleMenu: View {
    let model: AppModel
    /// The most that the menu may take with the name of the preset, or nil if there is only
    /// room for the symbol.
    let nameWidth: CGFloat?

    /// VoiceOver takes a menu's name from the picture in its title.
    private static let icon =
        NSImage(systemSymbolName: "shuffle", accessibilityDescription: "Shuffle") ?? NSImage()

    var body: some View {
        let name = model.shufflePresetInUse?.name ?? ShuffleText.custom
        AtMost(width: nameWidth ?? .infinity) {
            Menu {
                ShuffleMenuItems(model: model)
            } label: {
                if nameWidth == nil {
                    Image(nsImage: Self.icon)
                } else {
                    Label {
                        Text(name)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } icon: {
                        Image(nsImage: Self.icon)
                    }
                }
            }
        }
        .disabled(model.isUpdatingSort)
        .help("Shuffle: \(name)")
        .accessibilityLabel("Shuffle")
        .accessibilityValue(name)
        .accessibilityHint("Chooses how photos are shuffled.")
    }
}

/// Shows the photos in a new random order.
struct ReshuffleButton: View {
    let model: AppModel

    var body: some View {
        Button {
            Task { await model.reshuffleCurrentFolder() }
        } label: {
            // Not two arrows in a circle: those stand for indexing in the folder tree.
            Label("Reshuffle", systemImage: "dice")
        }
        .disabled(model.folderSortOrder != .random || model.isUpdatingSort)
        .help("Reshuffle: show the photos in a new random order")
        .accessibilityLabel("Reshuffle")
        .accessibilityHint("Shows this folder in a new random order, and other folders the next time you open them.")
    }
}

/// The items of the shuffle menu: all presets and the settings.
struct ShuffleMenuItems: View {
    let model: AppModel

    var body: some View {
        Group {
            Section("Shuffle Presets") {
                ForEach(model.shufflePresets.all) { preset in
                    CheckedItem(preset.name, isChecked: preset.id == model.shufflePresetInUse?.id) {
                        await model.applyShuffleSettings(
                            ShuffleSettingsChange(settings: preset.settings, seed: .kept))
                    }
                    .accessibilityHint("Shows this folder in random order with this preset.")
                }
            }
            Divider()
            Button("Shuffle Settings…") {
                Task { await model.openShuffleSettings() }
            }
            .accessibilityHint("Chooses how photos are shuffled.")
        }
        .disabled(model.isUpdatingSort)
    }
}

/// A menu item for one of several choices. In a menu, a `Toggle` is an item with a check
/// mark, which macOS draws and VoiceOver reads.
struct CheckedItem: View {
    let name: String
    let isChecked: Bool
    let choose: @MainActor () async -> Void

    init(_ name: String, isChecked: Bool, choose: @escaping @MainActor () async -> Void) {
        self.name = name
        self.isChecked = isChecked
        self.choose = choose
    }

    var body: some View {
        // Choosing the checked one again must not remove its check mark.
        Toggle(name, isOn: Binding(get: { isChecked }, set: { _ in Task { await choose() } }))
    }
}

/// Lets a view be as wide as it likes up to a limit. `frame(maxWidth:)` would take the
/// whole width even if the view needs less.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        return CGSize(width: min(ideal.width, width), height: ideal.height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

#if DEBUG
#Preview("Shuffle menu and Reshuffle") {
    let model = PreviewFixtures.makeShuffledModel()
    return VStack(alignment: .leading) {
        ForEach([nil, 90, 200] as [CGFloat?], id: \.self) { width in
            HStack {
                ShuffleMenu(model: model, nameWidth: width)
                ReshuffleButton(model: model)
                    .labelStyle(.iconOnly)
            }
        }
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .padding(24)
}
#endif
