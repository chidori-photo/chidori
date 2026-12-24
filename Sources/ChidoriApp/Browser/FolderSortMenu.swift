import SwiftUI
import ChidoriDomain

/// Chooses the order of the open folder, how it is shuffled, and reshuffles it.
///
/// The menu label always names the current order as text, so the setting is
/// never conveyed by an icon alone.
struct FolderSortMenu: View {
    let model: AppModel
    /// Whether the title begins with "Sort:". The symbol says it too.
    var showsWord = true

    /// VoiceOver takes a menu's name from the picture in its title. Without a
    /// description, that would be the symbol's, "sort".
    private static let icon =
        NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort order") ?? NSImage()

    var body: some View {
        Menu {
            FolderSortMenuItems(model: model)
        } label: {
            Label {
                let name = FolderSortText.name(for: model.folderSortOrder)
                Text(showsWord ? "Sort: \(name)" : name)
            } icon: {
                Image(nsImage: Self.icon)
            }
        }
        .disabled(model.isUpdatingSort)
        .accessibilityLabel("Sort order")
        .accessibilityValue(
            FolderSortText.value(for: model.folderSortOrder, presetName: model.shufflePresetInUse?.name))
        .accessibilityHint("Chooses how items in this folder are ordered.")
    }
}

extension AppModel {
    /// The preset in use, if the photos are shuffled with the settings of one.
    var shufflePresetInUse: ShufflePreset? {
        folderSortOrder == .random ? shufflePresets.preset(matching: shuffleSettings) : nil
    }

    func openShuffleSettings() async {
        if let draft = await makeShuffleSettingsDraft() {
            shuffleSettingsSheet = ShuffleSettingsSheet(draft: draft)
        }
    }
}

/// The items of the sort menu, for the grid's toolbar and the View menu.
struct FolderSortMenuItems: View {
    let model: AppModel

    var body: some View {
        // Several views without a container become several menu items.
        Group {
            ForEach(FolderSortOrder.allCases, id: \.self) { order in
                item(FolderSortText.name(for: order), isSelected: order == model.folderSortOrder) {
                    await model.setFolderSortOrder(order)
                }
            }
            Section("Shuffle Presets") {
                ForEach(model.shufflePresets.all) { preset in
                    item(preset.name, isSelected: preset.id == model.shufflePresetInUse?.id) {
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
            Button("Reshuffle") {
                Task { await model.reshuffleCurrentFolder() }
            }
            .disabled(model.folderSortOrder != .random || model.isUpdatingSort)
            .accessibilityLabel("Reshuffle random order")
            .accessibilityHint("Shows this folder in a new random order, and other folders the next time you open them.")
        }
        .disabled(model.isUpdatingSort)
    }

    private func item(
        _ name: String, isSelected: Bool, choose: @escaping @MainActor () async -> Void
    ) -> some View {
        Button {
            Task { await choose() }
        } label: {
            if isSelected {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
        .accessibilityLabel(isSelected ? "\(name), selected" : name)
    }
}

/// The four sort orders, for the sort menu in the grid's toolbar.
struct SortOrderItems: View {
    let model: AppModel

    var body: some View {
        FolderSortMenuItems(model: model)
    }
}

/// The presets and the shuffle settings, for a menu of their own in the grid's toolbar.
struct ShuffleMenuItems: View {
    let model: AppModel

    var body: some View {
        Text("")
    }
}

/// What the shuffle settings start with. `Identifiable` lets a sheet show it, and
/// a new ID each time makes SwiftUI start with the new draft.
struct ShuffleSettingsSheet: Identifiable {
    let id = UUID()
    let draft: ShuffleSettingsDraft
}

extension View {
    /// Shows the shuffle settings while `model` has a draft of them.
    func showsShuffleSettings(model: AppModel) -> some View {
        @Bindable var model = model
        return sheet(item: $model.shuffleSettingsSheet) { sheet in
            ShuffleSettingsView(
                draft: sheet.draft,
                presets: model.shufflePresets,
                makeSeed: { model.makeShuffleSeed() },
                onPresetsChange: { model.saveShufflePresets($0) },
                onApply: { change in
                    model.shuffleSettingsSheet = nil
                    Task { await model.applyShuffleSettings(change) }
                },
                onCancel: { model.shuffleSettingsSheet = nil }
            )
        }
    }
}

#if DEBUG
#Preview("Folder sort menu") {
    FolderSortMenu(model: PreviewFixtures.makeModel())
        .padding(24)
}

#Preview("Folder sort menu, random order") {
    FolderSortMenu(model: PreviewFixtures.makeShuffledModel())
        .padding(24)
}
#endif
