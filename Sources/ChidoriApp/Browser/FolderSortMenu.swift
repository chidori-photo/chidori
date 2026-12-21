import SwiftUI
import ChidoriDomain

/// Sort-order and reshuffle controls for the selected folder.
///
/// The menu label always names the current order as text, so the setting is
/// never conveyed by an icon alone.
struct FolderSortMenu: View {
    let model: AppModel

    var body: some View {
        Menu {
            ForEach(FolderSortOrder.allCases, id: \.self) { order in
                Button {
                    Task { await model.setFolderSortOrder(order) }
                } label: {
                    if order == model.folderSortOrder {
                        Label(FolderSortText.name(for: order), systemImage: "checkmark")
                    } else {
                        Text(FolderSortText.name(for: order))
                    }
                }
                .accessibilityLabel(
                    order == model.folderSortOrder
                        ? "\(FolderSortText.name(for: order)), selected"
                        : FolderSortText.name(for: order)
                )
            }
            Divider()
            Button("Reshuffle") {
                Task { await model.reshuffleCurrentFolder() }
            }
            .disabled(model.folderSortOrder != .random || model.isUpdatingSort)
            .accessibilityLabel("Reshuffle random order")
            .accessibilityHint("Assigns new random order to items in this folder.")
        } label: {
            Label("Sort: \(FolderSortText.name(for: model.folderSortOrder))", systemImage: "arrow.up.arrow.down")
        }
        .disabled(model.isUpdatingSort)
        .accessibilityLabel("Sort order")
        .accessibilityValue(FolderSortText.name(for: model.folderSortOrder))
        .accessibilityHint("Chooses how items in this folder are ordered.")
    }
}


#if DEBUG
#Preview("Folder sort menu") {
    FolderSortMenu(model: PreviewFixtures.makeModel())
        .padding(24)
}
#endif
