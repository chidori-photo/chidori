import ChidoriDomain
import ChidoriServices

/// The folder or smart collection that is open: its photos and videos as IDs in the order
/// they are shown, and the details of those that are in memory.
///
/// `ReadPhotos` is what one read of the catalog returned and never changes.
/// This is what the browser keeps while the user scrolls and filters.
struct OpenFolderContents: Sendable {
    let opened: OpenedSource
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

    /// The open folder, or nil for a smart collection.
    var folder: Folder? { opened.folder }
    /// Tells whether two of them are the same view.
    var source: PhotoSource { opened.source }

    /// Whether an item just read from the catalog still belongs here.
    func includes(_ item: MediaItem) -> Bool {
        snapshot.population.includes(item, in: opened)
    }

    /// A folder without a filter.
    init(
        folder: Folder, snapshot: MediaIDSnapshot, loadedItems: LoadedMediaItems,
        hasPhotosInSubfolders: Bool? = nil
    ) {
        self.init(
            opened: .folder(folder), snapshot: snapshot, allItems: snapshot, filter: MediaFilter(),
            loadedItems: loadedItems, hasPhotosInSubfolders: hasPhotosInSubfolders
        )
    }

    init(
        opened: OpenedSource, snapshot: MediaIDSnapshot, allItems: MediaIDSnapshot, filter: MediaFilter,
        loadedItems: LoadedMediaItems, hasPhotosInSubfolders: Bool?
    ) {
        self.opened = opened
        self.snapshot = snapshot
        self.allItems = allItems
        self.filter = filter
        self.loadedItems = loadedItems
        self.hasPhotosInSubfolders = hasPhotosInSubfolders
    }

    /// The same photos after the smart collection got another name or place.
    func with(_ collection: CollectionReference) -> OpenFolderContents {
        OpenFolderContents(
            opened: .collection(collection), snapshot: snapshot, allItems: allItems, filter: filter,
            loadedItems: loadedItems, hasPhotosInSubfolders: hasPhotosInSubfolders)
    }

    /// The same photos after the folder's label or state changed, or what is in its
    /// subfolders. If nobody looked there, that stays.
    func with(_ folder: Folder, hasPhotosInSubfolders: Bool? = nil) -> OpenFolderContents {
        OpenFolderContents(
            opened: .folder(folder), snapshot: snapshot, allItems: allItems, filter: filter,
            loadedItems: loadedItems,
            hasPhotosInSubfolders: hasPhotosInSubfolders ?? self.hasPhotosInSubfolders
        )
    }
}

/// Photos that were just read from the catalog and are about to be shown.
struct ReadPhotos: Sendable {
    let opened: OpenedSource
    let snapshot: MediaIDSnapshot
    /// The details of some of them, or none.
    let items: [MediaItem]
    /// See `FolderContents`.
    let hasPhotosInSubfolders: Bool?

    init(opened: OpenedSource, snapshot: MediaIDSnapshot, items: [MediaItem], hasPhotosInSubfolders: Bool? = nil) {
        self.opened = opened
        self.snapshot = snapshot
        self.items = items
        self.hasPhotosInSubfolders = hasPhotosInSubfolders
    }

    init(_ contents: FolderContents) {
        self.init(
            opened: .folder(contents.folder), snapshot: contents.snapshot, items: contents.items,
            hasPhotosInSubfolders: contents.hasPhotosInSubfolders)
    }
}

extension OpenedSource {
    /// What the window calls it.
    var name: String {
        switch self {
        case .folder(let folder): folder.displayName
        case .collection(let collection): CollectionText.name(collection.name)
        }
    }
}
