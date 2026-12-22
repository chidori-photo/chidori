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
                        activeJobNotice(for: contents.folder)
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
    private func activeJobNotice(for folder: Folder) -> some View {
        // A folder that is itself indexing has no action button to explain.
        if let coverage = snapshot.coverage, folder.indexState != .indexing,
           coverage.hasUserJob || (coverage.hasActiveJob && model.isIndexing) {
            let message = LibrarySummaryText.waitForJobText(
                isIndexing: model.isIndexing,
                hasFailed: folder.failure != nil
            )
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityLabel(message)
        }
    }

    /// `ViewThatFits` shows the first of its views that fits the width. In a
    /// narrow window the menus get a line of their own, so no title is cut off.
    private func header(_ contents: OpenFolderContents) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                folderTitle(contents.folder)
                folderState(contents.folder)
                folderMenus(contents.folder)
                indexButton(contents)
            }
            // Room for every title. Without it, a longer state or label could
            // change the number of lines and move the photos.
            .frame(minWidth: 800)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    folderTitle(contents.folder)
                    folderState(contents.folder)
                    indexButton(contents)
                }
                HStack(spacing: 8) {
                    folderMenus(contents.folder)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func folderTitle(_ folder: Folder) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(folder.displayName)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            Text(folder.path.displayPath)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        // `ViewThatFits` asks for the ideal width, which would otherwise be that
        // of the whole path.
        .frame(minWidth: 60, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
        .help(folder.path.displayPath)
    }

    private func folderState(_ folder: Folder) -> some View {
        Text(LibrarySummaryText.folderStateText(folder))
            .font(.callout)
            .foregroundStyle(.secondary)
            // The name and path give way first.
            .layoutPriority(1)
            .accessibilityLabel(
                "Folder state: \(LibrarySummaryText.folderStateText(folder))"
            )
    }

    /// `@ViewBuilder` returns both menus as separate views, which the `HStack`
    /// around them lays out.
    @ViewBuilder
    private func folderMenus(_ folder: Folder) -> some View {
        ColorLabelMenu(
            label: folder.colorLabel,
            isDisabled: model.isUpdatingLabel,
            accessibilityName: "Folder color label",
            onSelect: { label in
                Task { await model.setFolderLabel(label, for: folder.id) }
            }
        )
        FolderSortMenu(model: model)
    }

    @ViewBuilder
    private func indexButton(_ contents: OpenFolderContents) -> some View {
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
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var missingNotice: some View {
        let message = "Missing. This folder is no longer on the NAS. Its items and color labels are kept in case it comes back."
        return Text(message)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityLabel(message)
    }

    @ViewBuilder
    private func stateNotice(_ folder: Folder) -> some View {
        switch folder.indexState {
        case .notIndexed:
            Text(LibrarySummaryText.notIndexedText(isRoot: folder.isRoot))
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        case .stale:
            Text("Stale. Cataloged items are shown, but the folder may have external changes. Index it again to refresh.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityLabel("Stale. Cataloged items are shown, but the folder may have external changes. Index it again to refresh.")
        case .indexing:
            Text("Indexing. Partial results are shown and update while indexing continues.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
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
                itemBar(selectedItem(in: contents))
                Divider()
                // Measures the height that is left, whatever is shown above.
                GeometryReader { space in
                    photos(contents, showsFilmstrip: ThumbnailGridMetrics.fitsFilmstrip(
                        inHeight: space.size.height
                    ))
                }
            }
        }
    }

    private func photos(_ contents: OpenFolderContents, showsFilmstrip: Bool) -> some View {
        VStack(spacing: 0) {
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
            if showsFilmstrip {
                let height = ThumbnailGridMetrics.filmstripHeight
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
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            }
        }
    }

    private func selectedItem(in contents: OpenFolderContents) -> MediaItem? {
        guard let selectedItemID = model.selectedItemID else {
            return nil
        }
        return contents.loadedItems[selectedItemID]
    }

    /// One row for the selected item and the thumbnail size. It is there without
    /// a selection too, with its controls disabled, so that selecting a photo
    /// never moves the photos.
    private func itemBar(_ item: MediaItem?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                itemName(item)
                itemLabelMenu(item)
                itemActions(item)
                Text("Thumbnail size")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
                    // The slider has the same label.
                    .accessibilityHidden(true)
                thumbnailSizeSlider
                    .frame(width: 160)
            }
            // Room for every title, so that no color label changes the layout.
            .frame(minWidth: 900)
            HStack(spacing: 8) {
                itemName(item)
                itemLabelMenu(item)
                Menu("Actions") {
                    itemActions(item)
                }
                .fixedSize()
                .disabled(item == nil)
                .accessibilityLabel(item.map { "Actions for \($0.displayName)" } ?? "Actions, nothing selected")
                // The symbol says what the slider does where its title has no room.
                HStack(spacing: 4) {
                    Image(systemName: "photo")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        // The slider has a label.
                        .accessibilityHidden(true)
                    thumbnailSizeSlider
                }
                .frame(width: 90)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// The details of a selected item can still be on their way, or couldn't be
    /// read. Its cell says the same.
    static func itemNameText(_ name: String?, selectedID: Int64?, unavailableIDs: Set<Int64>) -> String {
        guard let selectedID else {
            return "Nothing selected"
        }
        return name ?? (unavailableIDs.contains(selectedID) ? "Unavailable" : "Loading…")
    }

    private func itemName(_ item: MediaItem?) -> some View {
        Text(Self.itemNameText(
            item?.displayName,
            selectedID: model.selectedItemID,
            unavailableIDs: model.unavailableItemIDs
        ))
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
            .help(item?.displayName ?? "")
            .frame(minWidth: 40, idealWidth: 120, maxWidth: .infinity, alignment: .leading)
    }

    /// Left of the other controls, so that a longer label name takes its space
    /// from the file name and doesn't move them.
    private func itemLabelMenu(_ item: MediaItem?) -> some View {
        ColorLabelMenu(
            label: item?.colorLabel,
            isDisabled: item == nil || model.isUpdatingLabel,
            accessibilityName: item.map { "Color label for \($0.displayName)" } ?? "Item color label, nothing selected",
            onSelect: { label in
                Task { await model.setSelectedItemLabel(label) }
            }
        )
        // Keeps the width of its title, so that the file name is cut off first.
        .fixedSize()
    }

    /// Buttons in a wide window and items of the Actions menu in a narrow one.
    /// SwiftUI draws a `Button` inside a `Menu` as a menu item.
    private func itemActions(_ item: MediaItem?) -> some View {
        // Every action there is, so that none can be missing in one of the two.
        ForEach(MediaItemBrowserAction.allCases, id: \.self) { action in
            let text = Self.itemActionText(action)
            itemButton(text.title, action, item)
                .accessibilityLabel("\(text.title): \(item?.displayName ?? "nothing selected")")
                .accessibilityHint(text.hint)
        }
    }

    private static func itemActionText(_ action: MediaItemBrowserAction) -> (title: String, hint: String) {
        switch action {
        case .quickLook:
            ("Quick Look", "Opens a system preview of this item.")
        case .revealInFinder:
            ("Reveal in Finder", "Shows this file in Finder without changing it.")
        case .openVideoExternally:
            ("Open in Player", "Opens a video in an installed player or the default video app. Not for photos.")
        }
    }

    private func itemButton(
        _ title: String,
        _ action: MediaItemBrowserAction,
        _ item: MediaItem?
    ) -> some View {
        Button(title) {
            Task { await model.performMediaItemAction(action, forItemID: item?.id) }
        }
        .disabled(item.map { !model.canPerformMediaItemAction(action, for: $0) } ?? true)
    }

    private var thumbnailSizeSlider: some View {
        Slider(
            value: Binding(
                get: { model.thumbnailSize },
                set: { model.setThumbnailSize($0) }
            ),
            in: ThumbnailGridMetrics.minimumSide...ThumbnailGridMetrics.maximumSide,
            step: 16
        )
        .help("Thumbnail size")
        .accessibilityLabel("Thumbnail size")
        .accessibilityValue("\(Int(model.thumbnailSize)) points")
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
