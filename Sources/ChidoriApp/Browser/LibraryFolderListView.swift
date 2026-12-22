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
                detail: row.folder.colorLabel.map(ColorLabelText.labelText),
                mayHaveChildren: row.folder.mayHaveMoreSubfolders
            )
        }
        return OutlineNodeSnapshot.makeTree(from: flatRows, reusing: previous)
    }
}

/// The known folder tree with a mark for every folder, hosted by the shared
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
        VStack(spacing: 0) {
            HStack {
                Text("Folders")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if model.folderNodes.isEmpty {
                Text("No folders yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OutlineTreeView(
                    nodes: model.folderNodes,
                    selection: selection,
                    accessibilityLabel: "Folders",
                    onExpand: { await model.listSubfolders(of: $0) },
                    menuItems: { model.folderMenu(for: $0) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error = model.folderListingError {
                Divider()
                listingMessage(error)
            }
        }
    }

    private func listingMessage(_ error: AppModel.FolderListingError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(error.userMessage)
                .font(.callout)
                // Wraps onto more lines instead of being cut off.
                .fixedSize(horizontal: false, vertical: true)
            Button("Dismiss") {
                model.dismissFolderListingError()
            }
            .controlSize(.small)
            .accessibilityLabel("Dismiss Folder Message")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
#Preview("Folder that couldn't be listed") {
    let model = PreviewFixtures.makeNotIndexedModel()
    model.folderListingError = .init(folderName: "Trips", reason: .permissionDenied)
    return LibraryFolderListView(model: model)
        .frame(width: 280, height: 340)
}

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
