import SwiftUI
import ChidoriDomain
import ChidoriServices

enum LibraryFolderOutline {
    static func nodes(from rows: [LibraryFolderRow]) -> [OutlineNodeSnapshot<Int64>] {
        []
    }
}

/// The known folder tree with explicit index states and indentation by depth.
struct LibraryFolderListView: View {
    let model: AppModel

    private var selection: Binding<Int64?> {
        Binding(
            get: { model.selectedFolderID },
            set: { newValue in
                guard let newValue else {
                    return
                }
                Task { await model.selectFolder(newValue) }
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
            if model.folderRows.isEmpty {
                Text("No folders yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: selection) {
                    ForEach(model.folderRows, id: \.folder.id) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(row.folder.displayName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(LibrarySummaryText.folderStateText(row.folder.indexState))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        // Cap untrusted deep trees so names stay inside the
                        // sidebar instead of being pushed past its width.
                        .padding(.leading, CGFloat(min(row.depth, 8)) * 12)
                        .tag(row.folder.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            "\(row.folder.displayName), \(LibrarySummaryText.folderStateText(row.folder.indexState))"
                        )
                    }
                }
                .listStyle(.sidebar)
                .accessibilityLabel("Folders")
            }
        }
    }
}

/// Content pane for the selected folder: explicit state copy and partial
/// results without pretending an unindexed folder is empty.
struct FolderContentsView: View {
    let model: AppModel
    let snapshot: LibrarySnapshot

    private var volumeAvailable: Bool {
        snapshot.volumeStatus?.availability != .unavailable
    }

    private var actionsDisabled: Bool {
        model.isIndexing
            || model.isChoosingIndexFolders
            || model.isAddingRootFolder
            || snapshot.coverage?.activeJob != nil
            || !volumeAvailable
    }

    var body: some View {
        Group {
            if let contents = model.folderContents,
               model.selectedFolderID == contents.folder.id {
                VStack(alignment: .leading, spacing: 0) {
                    if let error = model.browserError {
                        browserErrorBanner(error)
                    }
                    header(contents)
                    Divider()
                    partialCoverageBanner
                    stateNotice(contents.folder.indexState)
                    activeJobNotice(for: contents.folder.indexState)
                    if contents.folder.indexState != .notIndexed {
                        itemList(contents)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let error = model.browserError, model.selectedFolderID == nil {
                VStack(spacing: 8) {
                    Text(error.userMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(error.userMessage)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading selected folder")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func browserErrorBanner(_ error: AppModel.BrowserError) -> some View {
        Text(error.userMessage)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.25), in: Rectangle())
            .accessibilityLabel(error.userMessage)
    }

    @ViewBuilder
    private func activeJobNotice(for state: IndexState) -> some View {
        // A folder that is itself indexing has no action button to explain.
        if snapshot.coverage?.activeJob != nil, state != .indexing {
            let message = model.isIndexing
                ? "Indexing is in progress. Index this folder after the active job finishes."
                : "Resume or finish the active index job before indexing this folder."
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityLabel(message)
        }
    }

    private func header(_ contents: FolderContents) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(contents.folder.displayName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(contents.folder.path.displayPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(LibrarySummaryText.folderStateText(contents.folder.indexState))
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityLabel(
                    "Folder state: \(LibrarySummaryText.folderStateText(contents.folder.indexState))"
                )
            if contents.folder.indexState != .indexing {
                let actionTitle = contents.folder.indexState == .notIndexed
                    ? "Index Folder"
                    : "Reindex Folder"
                Button(actionTitle) {
                    Task { await model.indexFolder(contents.folder.id) }
                }
                .disabled(actionsDisabled)
                .accessibilityLabel("\(actionTitle) \(contents.folder.displayName)")
                .accessibilityHint(
                    contents.folder.indexState == .notIndexed
                        ? "Indexes this folder and its subfolders."
                        : "Indexes this folder and its subfolders again."
                )
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var partialCoverageBanner: some View {
        if let coverage = snapshot.coverage, coverage.isPartial {
            Text("Partial coverage: results and counts cover indexed folders only.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.25), in: Rectangle())
                .accessibilityLabel("Partial coverage. Results and counts cover indexed folders only.")
        }
    }

    @ViewBuilder
    private func stateNotice(_ state: IndexState) -> some View {
        switch state {
        case .notIndexed:
            Text("Not indexed. Its contents aren't shown as an empty folder until you index it.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
                .accessibilityLabel("Not indexed. Its contents aren't shown as an empty folder until you index it.")
        case .stale:
            Text("Stale. Cataloged items are shown, but the folder may have external changes. Index it again to refresh.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
                .accessibilityLabel("Stale. Cataloged items are shown, but the folder may have external changes. Index it again to refresh.")
        case .indexing:
            Text("Indexing. Partial results are shown and update while indexing continues.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
                .accessibilityLabel("Indexing. Partial results are shown and update while indexing continues.")
        case .indexed:
            EmptyView()
        }
    }

    @ViewBuilder
    private func itemList(_ contents: FolderContents) -> some View {
        if contents.items.isEmpty {
            Text(contents.folder.indexState == .indexed
                ? "No supported media items in this folder."
                : "No items indexed yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(16)
                .accessibilityLabel(contents.folder.indexState == .indexed
                    ? "No supported media items in this folder."
                    : "No items indexed yet.")
        } else {
            List(contents.items, id: \.id) { item in
                HStack(spacing: 8) {
                    Text(item.displayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(LibrarySummaryText.mediaItemText(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.displayName), \(LibrarySummaryText.mediaItemText(item))")
            }
            .listStyle(.plain)
            .accessibilityLabel("Items in \(contents.folder.displayName)")
        }
    }
}
