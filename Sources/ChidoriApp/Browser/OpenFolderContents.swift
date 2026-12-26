import ChidoriDomain
import ChidoriServices

/// The folder that is open: its photos and videos as IDs in the order they are shown,
/// and the details of those that are in memory.
///
/// `FolderContents` is what one read of the catalog returned and never changes.
/// This is what the browser keeps while the user scrolls and filters.
struct OpenFolderContents: Sendable {
    let folder: Folder
    /// What the user sees: `allItems`, or those of them that `filter` finds. The grid,
    /// the filmstrip, Loupe view, the keys and the selection know only these.
    let snapshot: MediaIDSnapshot
    /// What the view has without a filter. Only this one is ever filtered, so its order
    /// is there again when the filter is cleared.
    let allItems: MediaIDSnapshot
    /// The filter that `snapshot` is the answer to. While photos are being looked for,
    /// the user may have chosen another one already (`FilterState.chosen`).
    let filter: MediaFilter
    /// Shared, not copied: a refresh replaces the folder and the order and keeps
    /// this object.
    let loadedItems: LoadedMediaItems
    /// What was read last (`FolderContents`). It can be from before the subfolders were shown
    /// or the folder had photos, so only `EmptyFolder` uses it. Nil if nobody looked yet.
    let hasPhotosInSubfolders: Bool?

    /// Without a filter.
    init(
        folder: Folder, snapshot: MediaIDSnapshot, loadedItems: LoadedMediaItems,
        hasPhotosInSubfolders: Bool? = nil
    ) {
        self.init(
            folder: folder, snapshot: snapshot, allItems: snapshot, filter: MediaFilter(),
            loadedItems: loadedItems, hasPhotosInSubfolders: hasPhotosInSubfolders
        )
    }

    init(
        folder: Folder, snapshot: MediaIDSnapshot, allItems: MediaIDSnapshot, filter: MediaFilter,
        loadedItems: LoadedMediaItems, hasPhotosInSubfolders: Bool?
    ) {
        self.folder = folder
        self.snapshot = snapshot
        self.allItems = allItems
        self.filter = filter
        self.loadedItems = loadedItems
        self.hasPhotosInSubfolders = hasPhotosInSubfolders
    }

    /// The same photos after the folder's label or state changed, or what is in its
    /// subfolders. If nobody looked there, that stays.
    func with(_ folder: Folder, hasPhotosInSubfolders: Bool? = nil) -> OpenFolderContents {
        OpenFolderContents(
            folder: folder, snapshot: snapshot, allItems: allItems, filter: filter,
            loadedItems: loadedItems,
            hasPhotosInSubfolders: hasPhotosInSubfolders ?? self.hasPhotosInSubfolders
        )
    }
}
