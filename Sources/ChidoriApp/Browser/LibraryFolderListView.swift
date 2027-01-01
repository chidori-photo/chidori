import SwiftUI
import ChidoriDomain
import ChidoriServices

enum LibraryFolderOutline {
    /// The labels have the names of their colors here. The user's own names replace those only in
    /// the rows in view, so a new one doesn't build the tree of all folders again.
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
                detail: row.folder.colorLabel.map(ColorLabelText.colors.outlineDetail),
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

    private let heading = SectionHeading(title: "Folders")

    var body: some View {
        if model.folderNodes.isEmpty {
            VStack(spacing: 0) {
                heading
                Text("No folders yet")
                    .font(.role(.explanation))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            OutlineTreeView(
                nodes: model.folderNodes,
                replacedMarks: model.indexingMarks,
                replacedDetails: model.labelText.replacedOutlineDetails,
                counts: model.photoCounts,
                spokenCount: LibrarySummaryText.mediaText,
                selection: selection,
                accessibilityLabel: "Folders",
                heading: AnyView(heading),
                onExpand: { await model.listSubfolders(of: $0) },
                menuItems: { model.folderMenu(for: $0) },
                closingItems: { model.closingFolders(clicked: $0).items },
                memory: model.folderTree.memory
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

#Preview("Folder marks and numbers") {
    let model = PreviewFixtures.makeFolderMarksModel()
    model.photoCounts = [1: 3_482_141, 3: 12_345, 5: 348_141, 7: 77, 8: 1_234, 11: 0, 12: 1_234_567]
    return LibraryFolderListView(model: model)
        .frame(width: 260, height: 340)
}

#Preview("Empty folder tree") {
    LibraryFolderListView(model: PreviewFixtures.makeNoRootModel())
        .frame(width: 280, height: 340)
}
#endif
