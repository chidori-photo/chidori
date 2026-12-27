import SwiftUI
import ChidoriDomain

/// The folder tree, to choose a folder for a rule. A click or Return takes one; the arrow keys only
/// go through them, as they do in every list that something is chosen from.
///
/// It has the folders that the sidebar has. Expanding one never looks for more on the NAS, so
/// choosing is quick and works without it.
struct FolderChoiceTree: View {
    let list: FolderList
    /// Gets nil if the user chose none.
    let onChoose: (Folder?) -> Void

    @State private var highlighted: [Int64]

    init(list: FolderList, chosen: Int64?, onChoose: @escaping (Folder?) -> Void) {
        self.list = list
        self.onChoose = onChoose
        _highlighted = State(initialValue: chosen.map { [$0] } ?? [])
    }

    var body: some View {
        Text(EditorText.foldersNotRead)
        .frame(width: 320, height: 320)
    }
}

#if DEBUG
#Preview {
    FolderChoiceTree(list: PreviewFixtures.makeModel().folderList, chosen: nil) { _ in }
}
#endif
