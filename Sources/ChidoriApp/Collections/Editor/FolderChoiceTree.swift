import SwiftUI
import ChidoriDomain

/// The folder tree, to choose a folder for a rule. A click or Return takes one; the arrow keys only
/// go through them, as they do in every list that something is chosen from.
///
/// It has the folders that the sidebar has. Expanding one never looks for more on the NAS, so
/// choosing is quick and works without it.
struct FolderChoiceTree: View {
    let list: FolderList
    let labels: ColorLabelText
    /// Gets nil if the user chose none.
    let onChoose: (Folder?) -> Void

    @State private var highlighted: [Int64]
    /// It begins anew each time.
    @State private var memory = OutlineMemory<Int64>()

    init(list: FolderList, labels: ColorLabelText, chosen: Int64?, onChoose: @escaping (Folder?) -> Void) {
        self.list = list
        self.labels = labels
        self.onChoose = onChoose
        _highlighted = State(initialValue: chosen.map { [$0] } ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OutlineTreeView(
                nodes: list.nodes,
                replacedDetails: labels.replacedOutlineDetails,
                selection: $highlighted,
                accessibilityLabel: "Folder for the rule",
                expandsOnlyKnown: true,
                onChoose: { onChoose(list.known([$0]).first) },
                allowsSeveral: false,
                onEscape: { onChoose(nil) },
                takesKeyboard: true,
                memory: memory
            )
            if list.mayMissFolders {
                Divider()
                Text(EditorText.foldersNotRead)
                    .font(.role(.explanation))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
            }
        }
        .frame(width: 320, height: 320)
    }
}

#if DEBUG
#Preview {
    FolderChoiceTree(list: PreviewFixtures.makeModel().folderList, labels: .colors, chosen: nil) { _ in }
}
#endif
