import SwiftUI
import ChidoriDomain

/// Chooses the order of the open folder, how it is shuffled, and reshuffles it.
///
/// The menu label always names the current order as text, so the setting is
/// never conveyed by an icon alone.
struct FolderSortMenu: View {
    let model: AppModel
    /// Set while the shuffle settings are open.
    @State private var settingsSheet: ShuffleSettingsSheet?

    private var isRandom: Bool {
        model.folderSortOrder == .random
    }

    /// The preset in use, if the settings are those of one.
    private var preset: ShufflePreset? {
        isRandom ? model.shufflePresets.preset(matching: model.shuffleSettings) : nil
    }

    var body: some View {
        Menu {
            ForEach(FolderSortOrder.allCases, id: \.self) { order in
                item(FolderSortText.name(for: order), isSelected: order == model.folderSortOrder) {
                    await model.setFolderSortOrder(order)
                }
            }
            Section("Shuffle Presets") {
                ForEach(model.shufflePresets.all) { preset in
                    item(preset.name, isSelected: preset.id == self.preset?.id) {
                        await model.applyShuffleSettings(
                            ShuffleSettingsChange(settings: preset.settings, seed: .kept))
                    }
                    .accessibilityHint("Shows this folder in random order with this preset.")
                }
            }
            Divider()
            Button("Shuffle Settings…") {
                Task {
                    if let (folderID, draft) = await model.makeShuffleSettingsDraft() {
                        settingsSheet = ShuffleSettingsSheet(folderID: folderID, draft: draft)
                    }
                }
            }
            .accessibilityHint("Chooses how photos are shuffled.")
            Button("Reshuffle") {
                Task { await model.reshuffleCurrentFolder() }
            }
            .disabled(!isRandom || model.isUpdatingSort)
            .accessibilityLabel("Reshuffle random order")
            .accessibilityHint("Shows this folder in a new random order.")
        } label: {
            Label("Sort: \(FolderSortText.name(for: model.folderSortOrder))", systemImage: "arrow.up.arrow.down")
        }
        .disabled(model.isUpdatingSort)
        .accessibilityLabel("Sort order")
        .accessibilityValue(
            FolderSortText.value(
                for: model.folderSortOrder, presetName: preset?.name,
                includesSubfolders: model.shuffleSettings.includesSubfolders))
        .accessibilityHint("Chooses how items in this folder are ordered.")
        .sheet(item: $settingsSheet) { sheet in
            ShuffleSettingsView(
                draft: sheet.draft,
                presets: model.shufflePresets,
                makeSeed: { model.makeShuffleSeed() },
                onPresetsChange: { model.saveShufflePresets($0) },
                onApply: { change in
                    settingsSheet = nil
                    Task { await model.applyShuffleSettings(change, folderID: sheet.folderID) }
                },
                onCancel: { settingsSheet = nil }
            )
        }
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

/// What the shuffle settings start with. `Identifiable` lets a sheet show it, and
/// a new ID each time makes SwiftUI start with the new draft.
private struct ShuffleSettingsSheet: Identifiable {
    let id = UUID()
    let folderID: Int64
    let draft: ShuffleSettingsDraft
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
