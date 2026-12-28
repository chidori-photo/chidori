import SwiftUI
import ChidoriDomain

/// Chooses the order of the photos in the grid's toolbar. `ShuffleMenu` is beside it in
/// random order.
struct FolderSortMenu: View {
    let model: AppModel
    var title = Title.full

    /// What there is room for. The tooltip always has all of it.
    enum Title {
        /// "Sort: Filename" after the symbol.
        case full
        /// The symbol and the name. The symbol says "Sort:" too.
        case withoutWord
        case onlyName
        /// In random order, the shuffle menu beside it says that as well.
        case onlySymbol
    }

    /// VoiceOver takes a menu's name from the picture in its title. Without a
    /// description, that would be the symbol's, "sort".
    private static let icon =
        NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort order") ?? NSImage()

    var body: some View {
        let name = FolderSortText.name(for: model.folderSortOrder)
        Menu {
            SortOrderItems(model: model)
        } label: {
            switch title {
            case .full, .withoutWord:
                Label {
                    Text(title == .full ? "Sort: \(name)" : name)
                } icon: {
                    Image(nsImage: Self.icon)
                }
            case .onlyName: Text(name)
            case .onlySymbol: Image(nsImage: Self.icon)
            }
        }
        .disabled(model.isUpdatingSort)
        .help("Sort: \(name)")
        .accessibilityLabel("Sort order")
        .accessibilityValue(name)
        .accessibilityHint("Chooses how items in this folder are ordered.")
    }
}

extension AppModel {
    func openShuffleSettings() async {
        if let draft = await makeShuffleSettingsDraft() {
            shuffleSettingsSheet = ShuffleSettingsSheet(draft: draft)
        }
    }
}

/// The sort orders as menu items.
struct SortOrderItems: View {
    let model: AppModel

    var body: some View {
        ForEach(FolderSortOrder.allCases, id: \.self) { order in
            CheckedItem(FolderSortText.name(for: order), isChecked: order == model.folderSortOrder) {
                await model.setFolderSortOrder(order)
            }
        }
        .disabled(model.isUpdatingSort)
    }
}

/// Everything about the order of the photos, for the View menu.
struct FolderSortMenuItems: View {
    let model: AppModel

    var body: some View {
        // Several views without a container become several menu items.
        SortOrderItems(model: model)
        Section("Shuffle") {
            ShuffleMenuItems(model: model)
        }
        ReshuffleButton(model: model)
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
                makeSeed: { model.makeShuffleSeed() },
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
