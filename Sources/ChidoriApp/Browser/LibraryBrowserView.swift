import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the window shows of the open folder: the messages, the photos with
/// their toolbar, and the filmstrip. A folder that isn't indexed says so
/// instead of looking empty.
struct FolderContentsView: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    /// Whether scroll bars are always visible and take space (`legacy`) or lie
    /// over the photos while scrolling (`overlay`). It follows System Settings
    /// and the connected mouse, so it can change while the window is open.
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    var body: some View {
        // Measures the height for the messages and the photos together.
        GeometryReader { space in
            content(messagesHeight: LibraryMessages.maxHeight(
                in: space.size.height - (model.showsFilterRow ? FilterBar.height : 0)
            ))
        }
        .background(LibraryPanels(model: model))
        .announcesFilter(model: model)
        .onReceive(
            NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)
        ) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }

    private func content(messagesHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            LibraryMessages(model: model, snapshot: snapshot, maxHeight: messagesHeight)
            if model.showsFilterRow {
                FilterBar(model: model)
            }
            if let contents = model.openContents {
                photos(contents)
            } else if let error = model.browserError, model.selectedFolderID == nil {
                VStack(spacing: 12) {
                    Text(error.userMessage)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    if error == .loadFailed {
                        LoadFolderAgainButton(model: model)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.showsShuffleProgress {
                // Another folder is opening. Canceling goes back to the one before.
                ShuffleProgressView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading selected folder")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A folder that was never indexed isn't shown as an empty one, and neither
    /// is one without items that is missing or couldn't be read. Any of them may
    /// still show items of subfolders. That a filter hides them all doesn't matter here.
    static func showsItems(of contents: OpenFolderContents) -> Bool {
        if contents.folder.isMissing || contents.folder.failure != nil || showsOnlySubfolders(contents) {
            return !contents.allItems.isEmpty
        }
        return contents.folder.indexState != .notIndexed
    }

    /// Whether the folder isn't indexed itself, but items of its subfolders are shown.
    static func showsOnlySubfolders(_ contents: OpenFolderContents) -> Bool {
        contents.folder.indexState == .notIndexed
            && contents.snapshot.population.includesSubfolders
            && !contents.allItems.isEmpty
    }

    private func photos(_ contents: OpenFolderContents) -> some View {
        // Measures the height between the messages, or else the window's
        // toolbar, and the lower edge of the window.
        GeometryReader { space in
            VStack(spacing: 0) {
                gridOrEmptyText(contents)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Like a toolbar, it floats above what scrolls under it.
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        GridToolbar(model: model)
                    }
                if model.showsFilmstrip, !contents.snapshot.isEmpty, Self.showsItems(of: contents),
                   ThumbnailGridMetrics.fitsFilmstrip(
                       inHeight: space.size.height, scrollerStyle: scrollerStyle
                   ) {
                    Divider()
                    filmstrip(contents)
                }
            }
        }
    }

    @ViewBuilder
    private func gridOrEmptyText(_ contents: OpenFolderContents) -> some View {
        if !Self.showsItems(of: contents) {
            // The message above says why there are no photos.
            Color.clear
        } else if contents.snapshot.isEmpty, !contents.filter.isEmpty, !contents.allItems.isEmpty {
            NothingFoundView(model: model)
        } else if contents.snapshot.isEmpty {
            EmptyFolderText(contents: contents)
        } else if model.loupe != nil {
            // Between the toolbars, so that nothing covers the photo.
            LoupeView(model: model, contents: contents)
        } else {
            grid(contents)
                // Photos scroll under the window's toolbar and the grid's own.
                .ignoresSafeArea(edges: .vertical)
        }
    }

    private func grid(_ contents: OpenFolderContents) -> some View {
        ThumbnailGridView(
            model: model,
            folderID: contents.folder.id,
            snapshot: contents.snapshot,
            snapshotRevision: model.folderSnapshotRevision,
            loadedItems: contents.loadedItems,
            unavailableItemIDs: model.unavailableItemIDs,
            accessibilityLabel: "Items in \(contents.folder.displayName)"
                + (contents.snapshot.population.includesSubfolders ? " and its subfolders" : ""),
            selection: model.selection,
            layout: .grid,
            thumbnailSize: model.thumbnailSize,
            scrollRestore: model.gridScrollRestore,
            coveredHeight: ThumbnailGridMetrics.gridToolbarHeight
        )
    }

    private func filmstrip(_ contents: OpenFolderContents) -> some View {
        ThumbnailGridView(
            model: model,
            folderID: contents.folder.id,
            snapshot: contents.snapshot,
            snapshotRevision: model.folderSnapshotRevision,
            loadedItems: contents.loadedItems,
            unavailableItemIDs: model.unavailableItemIDs,
            accessibilityLabel: "Filmstrip",
            selection: model.selection,
            layout: .filmstrip,
            scrollRestore: model.filmstripScrollRestore
        )
        .frame(height: ThumbnailGridMetrics.filmstripHeight(scrollerStyle: scrollerStyle))
    }
}

/// Stands in place of the photos if there are none.
struct EmptyFolderText: View {
    let contents: OpenFolderContents

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(16)
    }

    private var text: String {
        guard contents.folder.indexState == .indexed else {
            return "No items indexed yet."
        }
        return contents.snapshot.population.includesSubfolders
            ? "No supported media items in this folder or its indexed subfolders."
            : "No supported media items in this folder."
    }
}

#if DEBUG
#Preview("Folder contents") {
    FolderContentsView(
        model: PreviewFixtures.makeModel(includePartialFolders: false),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: false)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Random order with subfolders") {
    FolderContentsView(
        model: PreviewFixtures.makeShuffledModel(),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: false)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Shuffling takes a while") {
    FolderContentsView(
        model: PreviewFixtures.makeShuffledModel(showsProgress: true),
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
