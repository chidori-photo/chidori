import SwiftUI
import ChidoriDomain
import ChidoriServices

enum LibraryFolderOutline {
    static func nodes(
        from rows: [LibraryFolderRow],
        reusing previous: [OutlineNodeSnapshot<Int64>] = []
    ) -> [OutlineNodeSnapshot<Int64>] {
        let flatRows = rows.map { row in
            OutlineFlatRow(
                id: row.folder.id,
                parentID: row.folder.parentID,
                title: row.folder.displayName,
                detail: ColorLabelText.folderDetail(row.folder)
            )
        }
        return OutlineNodeSnapshot.makeTree(from: flatRows, reusing: previous)
    }
}

/// The known folder tree with explicit index states, hosted by the shared
/// AppKit outline presentation kit.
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
            if model.folderNodes.isEmpty {
                Text("No folders yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                OutlineTreeView(
                    nodes: model.folderNodes,
                    selection: selection,
                    accessibilityLabel: "Folders"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Content pane for the selected folder: explicit state copy and partial
/// results without pretending an unindexed folder is empty.
struct FolderContentsView: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    @State private var actionToConfirm: LibraryIndexAction?

    private var volumeAvailable: Bool {
        snapshot.volumeStatus?.availability != .unavailable
    }

    private var actionsDisabled: Bool {
        model.isIndexing
            || model.isRescanning
            || model.isChoosingIndexFolders
            || model.isAddingRootFolder
            // The user's own job replaces one that chidori started by itself.
            || snapshot.coverage?.hasUserJob == true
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
                    if let error = model.labelError {
                        labelErrorBanner(error)
                    }
                    if let error = model.sortError {
                        sortErrorBanner(error)
                    }
                    if let error = model.mediaActionError {
                        mediaActionErrorBanner(error)
                    }
                    header(contents)
                    Divider()
                    if contents.folder.isMissing {
                        missingNotice
                    } else {
                        if let failure = contents.folder.failure {
                            failureNotice(failure, in: contents)
                        } else {
                            stateNotice(contents.folder)
                        }
                        activeJobNotice(for: contents.folder.indexState)
                    }
                    if Self.showsItems(of: contents) {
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

    /// A folder that was never indexed isn't shown as an empty one, and neither
    /// is one without items that is missing or couldn't be read.
    static func showsItems(of contents: OpenFolderContents) -> Bool {
        contents.folder.isMissing || contents.folder.failure != nil
            ? !contents.snapshot.isEmpty
            : contents.folder.indexState != .notIndexed
    }

    /// Indexing reads the folder on the NAS, so a missing one can't be indexed.
    static func canIndex(_ folder: Folder) -> Bool {
        folder.indexState != .indexing && !folder.isMissing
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

    private func labelErrorBanner(_ error: AppModel.LabelActionError) -> some View {
        Text(error.userMessage)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.25), in: Rectangle())
            .accessibilityLabel(error.userMessage)
    }

    private func sortErrorBanner(_ error: AppModel.SortActionError) -> some View {
        Text(error.userMessage)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.25), in: Rectangle())
            .accessibilityLabel(error.userMessage)
    }

    private func mediaActionErrorBanner(_ error: MediaItemActionError) -> some View {
        let message = AppModel.mediaActionMessage(for: error)
        return Text(message)
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.25), in: Rectangle())
            .accessibilityLabel(message)
    }

    @ViewBuilder
    private func activeJobNotice(for state: IndexState) -> some View {
        // A folder that is itself indexing has no action button to explain.
        if let coverage = snapshot.coverage, state != .indexing,
           coverage.hasUserJob || (coverage.hasActiveJob && model.isIndexing) {
            let message = model.isIndexing
                ? "Indexing is in progress. Index this folder after the active job finishes."
                : "Finish or abandon the active index job before indexing this folder."
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityLabel(message)
        }
    }

    private func header(_ contents: OpenFolderContents) -> some View {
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
            Text(LibrarySummaryText.folderStateText(contents.folder))
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityLabel(
                    "Folder state: \(LibrarySummaryText.folderStateText(contents.folder))"
                )
            ColorLabelMenu(
                label: contents.folder.colorLabel,
                isDisabled: model.isUpdatingLabel,
                accessibilityName: "Folder color label",
                onSelect: { label in
                    Task { await model.setFolderLabel(label, for: contents.folder.id) }
                }
            )
            FolderSortMenu(model: model)
            // A folder that couldn't be read has Try Again below.
            if Self.canIndex(contents.folder), contents.folder.failure == nil {
                let isNew = contents.folder.indexState == .notIndexed
                // Indexing the root folder reads everything.
                let isRoot = contents.folder.isRoot
                let actionTitle = isNew ? "Index Folder" : "Reindex Folder"
                Button(isRoot ? "\(actionTitle)…" : actionTitle) {
                    if isRoot {
                        actionToConfirm = isNew ? .indexEverything : .reindexEverything
                    } else {
                        Task { await model.indexFolder(contents.folder.id) }
                    }
                }
                .disabled(actionsDisabled)
                .confirmsWholeLibrary($actionToConfirm, model: model)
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

    private func failureNotice(_ failure: FolderFailure, in contents: OpenFolderContents) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(
                LibrarySummaryText.failureNotice(failure, showsItems: !contents.snapshot.isEmpty),
                systemImage: "exclamationmark.triangle"
            )
            .font(.callout)
            // Wraps onto more lines instead of being cut off.
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Try Again") {
                Task { await model.retryFolder(contents.folder.id) }
            }
            .disabled(actionsDisabled)
            .accessibilityLabel("Try Again to Read \(contents.folder.displayName)")
            .accessibilityHint("Indexes this folder and what was skipped inside it.")
        }
        .padding(16)
    }

    private var missingNotice: some View {
        let message = "Missing. This folder is no longer on the NAS. Its items and color labels are kept in case it comes back."
        return Text(message)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(16)
            .accessibilityLabel(message)
    }

    @ViewBuilder
    private func stateNotice(_ folder: Folder) -> some View {
        switch folder.indexState {
        case .notIndexed:
            Text(LibrarySummaryText.notIndexedText(isRoot: folder.isRoot))
                .font(.callout)
                .padding(16)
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
    private func itemList(_ contents: OpenFolderContents) -> some View {
        if contents.snapshot.isEmpty {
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
            VStack(spacing: 0) {
                if let selected = selectedItem(in: contents) {
                    selectedItemLabelBar(selected)
                    Divider()
                }
                thumbnailSizeControl
                Divider()
                ThumbnailGridView(
                    model: model,
                    folderID: contents.folder.id,
                    snapshot: contents.snapshot,
                    snapshotRevision: model.folderSnapshotRevision,
                    loadedItems: contents.loadedItems,
                    unavailableItemIDs: model.unavailableItemIDs,
                    accessibilityLabel: "Items in \(contents.folder.displayName)",
                    selectedItemID: model.selectedItemID,
                    layout: .grid,
                    thumbnailSize: model.thumbnailSize,
                    scrollRestore: model.gridScrollRestore
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ThumbnailGridView(
                    model: model,
                    folderID: contents.folder.id,
                    snapshot: contents.snapshot,
                    snapshotRevision: model.folderSnapshotRevision,
                    loadedItems: contents.loadedItems,
                    unavailableItemIDs: model.unavailableItemIDs,
                    accessibilityLabel: "Filmstrip",
                    selectedItemID: model.selectedItemID,
                    layout: .filmstrip,
                    scrollRestore: model.filmstripScrollRestore
                )
                .frame(maxWidth: .infinity, minHeight: 198, maxHeight: 198)
            }
        }
    }

    private func selectedItem(in contents: OpenFolderContents) -> MediaItem? {
        guard let selectedItemID = model.selectedItemID else {
            return nil
        }
        return contents.loadedItems[selectedItemID]
    }

    private func selectedItemLabelBar(_ item: MediaItem) -> some View {
        HStack(spacing: 8) {
            Text(item.displayName)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Quick Look") {
                Task { await model.performMediaItemAction(.quickLook, forItemID: item.id) }
            }
            .disabled(!model.canPerformMediaItemAction(.quickLook, for: item))
            .accessibilityLabel("Quick Look \(item.displayName)")
            .accessibilityHint("Opens a system preview of this item.")
            Button("Reveal in Finder") {
                Task { await model.performMediaItemAction(.revealInFinder, forItemID: item.id) }
            }
            .disabled(!model.canPerformMediaItemAction(.revealInFinder, for: item))
            .accessibilityLabel("Reveal \(item.displayName) in Finder")
            .accessibilityHint("Shows this file in Finder without changing it.")
            if item.kind == .video {
                Button("Open in Player") {
                    Task { await model.performMediaItemAction(.openVideoExternally, forItemID: item.id) }
                }
                .disabled(!model.canPerformMediaItemAction(.openVideoExternally, for: item))
                .accessibilityLabel("Open \(item.displayName) in external player")
                .accessibilityHint("Opens this video in an installed player or the default video app.")
            }
            ColorLabelMenu(
                label: item.colorLabel,
                isDisabled: model.isUpdatingLabel,
                accessibilityName: "Color label for \(item.displayName)",
                onSelect: { label in
                    Task { await model.setSelectedItemLabel(label) }
                }
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var thumbnailSizeControl: some View {
        HStack(spacing: 8) {
            Text("Thumbnail size")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { model.thumbnailSize },
                    set: { model.setThumbnailSize($0) }
                ),
                in: ThumbnailGridMetrics.minimumSide...ThumbnailGridMetrics.maximumSide,
                step: 16
            )
            .frame(maxWidth: 220)
            .accessibilityLabel("Thumbnail size")
            .accessibilityValue("\(Int(model.thumbnailSize)) points")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

#if DEBUG
#Preview("Folder tree") {
    LibraryFolderListView(model: PreviewFixtures.makeModel())
        .frame(width: 280, height: 340)
}

#Preview("Folder contents") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(includePartialFolders: false),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: false)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Indexed folder in a partly indexed library") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(includePartialFolders: true),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Stale folder") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(selection: .videos, includePartialFolders: true),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Not indexed folder") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(selection: .archive, includePartialFolders: true),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Folder that couldn't be read") {
    FolderContentsView(
        model: PreviewFixtures.makeFailedFoldersModel(selection: .archive, failure: .permissionDenied),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Folder that couldn't be read this time") {
    FolderContentsView(
        model: PreviewFixtures.makeFailedFoldersModel(selection: .videos, failure: .timedOut),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Missing folder") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(selection: .missingFolder, includePartialFolders: true),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Empty indexed folder") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(selection: .emptyFolder, includePartialFolders: true),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Empty folder tree") {
    LibraryFolderListView(model: PreviewFixtures.makeNoRootModel())
        .frame(width: 280, height: 340)
}

#Preview("Error banners") {
    FolderContentsView(
        model: PreviewFixtures.makeErrorModel(),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Indexing folder") {
    FolderContentsView(
        model: PreviewFixtures.makeIndexingModel(),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: true)
    )
    .frame(width: 1000, height: 720)
}
#endif
