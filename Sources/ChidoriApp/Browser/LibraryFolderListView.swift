import SwiftUI
import ChidoriDomain
import ChidoriServices

enum LibraryFolderOutline {
    static func nodes(
        from rows: [LibraryFolderRow],
        marks: FolderTreeMarks,
        reusing previous: [OutlineNodeSnapshot<Int64>] = []
    ) -> [OutlineNodeSnapshot<Int64>] {
        let flatRows = rows.map { row in
            OutlineFlatRow(
                id: row.folder.id,
                parentID: row.folder.parentID,
                title: row.folder.displayName,
                mark: marks.mark(for: row.folder).outlineMark,
                detail: row.folder.colorLabel.map(ColorLabelText.outlineDetail),
                mayHaveChildren: row.folder.mayHaveMoreSubfolders
            )
        }
        return OutlineNodeSnapshot.makeTree(from: flatRows, reusing: previous)
    }
}

/// The known folder tree with the state of every folder, hosted by the shared
/// AppKit outline presentation kit.
struct LibraryFolderListView: View {
    let model: AppModel

    private var selection: Binding<[Int64]> {
        Binding(
            get: { model.selectedFolderIDs },
            set: { folderIDs in
                Task { await model.selectFolders(folderIDs) }
            }
        )
    }

    var body: some View {
        if model.folderNodes.isEmpty {
            Text("No folders yet")
                .font(.callout)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            OutlineTreeView(
                nodes: model.folderNodes,
                replacedMarks: model.indexingMarks,
                selection: selection,
                accessibilityLabel: "Folders",
                onExpand: { await model.listSubfolders(of: $0) },
                menuItems: { model.folderMenu(for: $0) }
            )
            // The tree fills the sidebar and scrolls under the toolbar.
            .ignoresSafeArea()
        }
    }
}

#if DEBUG
#Preview("Folder tree") {
    LibraryFolderListView(model: PreviewFixtures.makeModel())
        .frame(width: 280, height: 340)
}

#Preview("Folder marks") {
    LibraryFolderListView(model: PreviewFixtures.makeFolderMarksModel())
        // As wide as the pane when the app opens.
        .frame(width: 260, height: 340)
}

#Preview("Empty folder tree") {
    LibraryFolderListView(model: PreviewFixtures.makeNoRootModel())
        .frame(width: 280, height: 340)
}
#endif
