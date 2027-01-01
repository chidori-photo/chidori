import SwiftUI
import ChidoriDomain
import ChidoriServices

/// What the window shows of the open folder or smart collection: the messages, the photos
/// with their toolbar, and the filmstrip. A folder that isn't indexed says so
/// instead of looking empty.
struct FolderContentsView: View {
    let model: AppModel
    let snapshot: LibrarySnapshot
    /// Whether scroll bars are always visible and take space (`legacy`) or lie
    /// over the photos while scrolling (`overlay`). It follows System Settings
    /// and the connected mouse, so it can change while the window is open.
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle
    /// Loupe view and the toolbar share it, so that only one of them looks for the photo shown.
    @State private var neighborSearch = LoupeNeighborSearch()

    var body: some View {
        // Measures the height for the messages and the photos together.
        GeometryReader { space in
            // The messages are drawn over what follows, because the grid goes on under them.
            VStack(spacing: 0) {
                LibraryMessages(
                    model: model, snapshot: snapshot,
                    maxHeight: LibraryMessages.maxHeight(
                        in: space.size.height - (model.showsFilterRow ? FilterBar.height : 0)),
                    showsFilterRow: model.showsFilterRow,
                    isAnimated: model.loupe == nil
                )
                .zIndex(1)
                content(height: space.size.height, windowToolbar: space.safeAreaInsets.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(LibraryPanels(model: model))
        .announcesFilter(model: model)
        .onReceive(
            NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)
        ) { _ in
            scrollerStyle = NSScroller.preferredScrollerStyle
        }
    }

    /// - Parameters:
    ///   - height: With the messages and the filter row.
    ///   - windowToolbar: The height of the window's toolbar, which is above that.
    private func content(height: CGFloat, windowToolbar: CGFloat) -> some View {
        Group {
            if let contents = model.shownContents {
                photos(contents, height: height, windowToolbar: windowToolbar)
                    // Each folder and smart collection gets views of its own, so none begins where the last
                    // one was scrolled to.
                    .id(contents.source)
            } else if let progress = model.orderProgress {
                // Another folder is opening. Canceling goes back to the one before.
                OrderProgressView(model: model, progress: progress)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.browserError {
                VStack(spacing: 12) {
                    Text(error.userMessage)
                        .font(.role(.explanation))
                        .multilineTextAlignment(.center)
                    if error == .loadFailed {
                        LoadFolderAgainButton(model: model)
                    }
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The first folder is opening. `orderProgress` follows if that takes a while.
                Color.clear
            }
        }
        // What is replaced goes at once, here and wherever this is below. Without it, SwiftUI
        // may leave the photos from before in the window, where keys and menus still find them.
        .transition(.identity)
    }

    /// A folder that was never indexed isn't shown as an empty one, and neither
    /// is one without items that is missing or couldn't be read. Any of them may
    /// still show items of subfolders. That a filter hides them all doesn't matter here.
    static func showsItems(of contents: OpenFolderContents) -> Bool {
        guard let folder = contents.folder else {
            return true
        }
        if folder.isMissing || folder.failure != nil || showsOnlySubfolders(contents) {
            return !contents.allItems.isEmpty
        }
        return folder.indexState != .notIndexed
    }

    /// Whether the folder isn't indexed itself, but items of its subfolders are shown.
    static func showsOnlySubfolders(_ contents: OpenFolderContents) -> Bool {
        contents.folder?.indexState == .notIndexed
            && contents.snapshot.population.includesSubfolders
            && !contents.allItems.isEmpty
    }

    private func photos(_ contents: OpenFolderContents, height: CGFloat, windowToolbar: CGFloat) -> some View {
        // Measures the height between the messages, or else the window's
        // toolbar, and the lower edge of the window.
        GeometryReader { space in
            VStack(spacing: 0) {
                // The messages and the filter row have the rest of the height. This is known
                // in the same pass of the layout, so a folder that opens with a message
                // starts below it.
                let coveredAtTop = height - space.size.height
                PhotosAboveToolbar(
                    photos: gridOrEmptyText(
                        contents, coveredAtTop: coveredAtTop, windowToolbar: windowToolbar,
                        gainedAtBottom: filmstripHeight(in: height) - filmstripHeight(in: space.size.height))
                        // Otherwise the grid may stay behind Loupe view, where it gets the keyboard,
                        // and be shown again later, when it doesn't take it.
                        .transition(.identity)
                        .frame(maxWidth: .infinity, maxHeight: .infinity),
                    toolbar: GridToolbar(model: model, neighborSearch: neighborSearch),
                    windowToolbar: windowToolbar)
                    // Under the messages and the filter row, so that no photo moves for them, and
                    // under the window's toolbar, up to the window's edge.
                    .padding(.top, -coveredAtTop - windowToolbar)
                if !contents.snapshot.isEmpty, Self.showsItems(of: contents),
                   let largestSide = largestFilmstripSide(in: space.size.height) {
                    FilmstripPane(
                        model: model, contents: contents,
                        largestSide: largestSide, scrollerStyle: scrollerStyle
                    )
                    .transition(.identity)
                }
            }
        }
    }

    /// The largest thumbnails that the filmstrip has room for, or nil if it isn't shown.
    private func largestFilmstripSide(in height: CGFloat) -> Double? {
        model.showsFilmstrip
            ? ThumbnailGridMetrics.largestFilmstripSide(inHeight: height, scrollerStyle: scrollerStyle) : nil
    }

    /// How much of this height the filmstrip takes.
    private func filmstripHeight(in height: CGFloat) -> Double {
        largestFilmstripSide(in: height).map {
            FilmstripPane.height(side: model.filmstripSize.drawn(upTo: $0), scrollerStyle: scrollerStyle)
        } ?? 0
    }

    @ViewBuilder
    private func gridOrEmptyText(
        _ contents: OpenFolderContents, coveredAtTop: CGFloat, windowToolbar: CGFloat, gainedAtBottom: CGFloat
    ) -> some View {
        if model.loupe == nil, !contents.snapshot.isEmpty, Self.showsItems(of: contents) {
            grid(contents, coveredAtTop: coveredAtTop, windowToolbar: windowToolbar, gainedAtBottom: gainedAtBottom)
                .overlay(alignment: .top) {
                    NewPhotosButton(model: model)
                        .padding(.top, coveredAtTop + windowToolbar)
                }
                // Photos scroll under the window's toolbar and under the grid's own.
                .ignoresSafeArea(edges: .vertical)
        } else {
            Group {
                if !Self.showsItems(of: contents) {
                    // The message above says why there are no photos, until the user dismisses it.
                    if model.shownFolderNotice == nil, let notice = model.openFolderNotice {
                        DismissedFolderNotice(model: model, notice: notice)
                    } else {
                        Color.clear
                    }
                } else if contents.snapshot.isEmpty, !contents.filter.isEmpty, !contents.allItems.isEmpty {
                    NothingFoundView(model: model)
                } else if contents.snapshot.isEmpty {
                    EmptyFolderText(model: model, contents: contents)
                } else {
                    LoupeView(model: model, contents: contents, neighborSearch: neighborSearch)
                }
            }
            // Between the messages, or else the window's toolbar, and the grid's, so that nothing
            // covers them.
            .padding(.top, coveredAtTop + windowToolbar)
            .ignoresSafeArea(edges: .top)
            .transition(.identity)
        }
    }

    private func grid(
        _ contents: OpenFolderContents, coveredAtTop: CGFloat, windowToolbar: CGFloat, gainedAtBottom: CGFloat
    ) -> some View {
        ThumbnailGridView(
            model: model,
            source: contents.source,
            snapshot: contents.snapshot,
            snapshotRevision: model.folderSnapshotRevision,
            loadedItems: contents.loadedItems,
            unavailableItemIDs: model.unavailableItemIDs,
            accessibilityLabel: "Items in \(contents.opened.name)"
                + (contents.snapshot.population.includesSubfolders ? " and its subfolders" : ""),
            selection: model.selection,
            layout: .grid,
            thumbnailSize: model.thumbnailSize,
            scrollRestore: model.gridScrollRestore,
            windowToolbar: windowToolbar,
            coveredAtTop: coveredAtTop,
            gainedAtBottom: gainedAtBottom,
            coveredAtBottom: ThumbnailGridMetrics.gridToolbarHeight
        )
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

#Preview("Photos of subfolders") {
    FolderContentsView(
        model: PreviewFixtures.makeShuffledModel(),
        snapshot: PreviewFixtures.snapshot(includePartialFolders: false)
    )
    .frame(width: 1000, height: 720)
}

#Preview("Shuffling takes a while") {
    FolderContentsView(
        model: PreviewFixtures.makeShuffledModel(progress: .shuffling),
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
