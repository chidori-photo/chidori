import ChidoriDomain

/// Use case that sets or clears a folder's color label.
public struct SetFolderColorLabel: Sendable {
    private let writer: any CatalogWriter

    public init(writer: any CatalogWriter) {
        self.writer = writer
    }

    public func execute(folderID: Int64, label: Label?) throws -> Folder {
        try writer.setFolderColorLabel(folderID: folderID, label: label)
    }
}

/// Selected items that the window has no details of, because nobody scrolled to
/// them. All it knows is that they are in the open view.
public struct UnseenMediaItems: Sendable {
    let ids: Set<Int64>
    let contents: FolderContents

    /// - Parameter contents: What the window shows. Its items don't matter.
    public init(ids: Set<Int64>, in contents: FolderContents) {
        self.ids = ids
        self.contents = contents
    }
}

/// Use case that sets or clears the color labels of a batch of media items.
public struct SetMediaItemColorLabels: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Labels all of them or none.
    ///
    /// `shown` are the items as the window shows them. If one has moved since,
    /// this throws `CatalogError.mediaItemMoved`. It does the same for an unseen item
    /// that has left the view.
    public func execute(
        _ shown: [MediaItem], unseen: UnseenMediaItems? = nil, label: Label?
    ) throws -> [MediaItem] {
        try change(shown, unseen: unseen, label: label).items
    }

    /// The same, with what it really changed, for undoing it.
    func change(
        _ shown: [MediaItem], unseen: UnseenMediaItems?, label: Label?
    ) throws -> (items: [MediaItem], change: ColorLabelChange) {
        try writer.setMediaItemColorLabels(shown + (unseen.map(read) ?? []), label: label)
    }

    /// Reads the items as they are now. The writer compares them once more, so
    /// whatever changes after this is noticed there.
    ///
    /// An ID is enough to know what the user meant. When matching gives a missing item
    /// a new place, it is still the same photo, and the new item it replaces is gone
    /// from the catalog.
    private func read(_ unseen: UnseenMediaItems) throws -> [MediaItem] {
        let contents = unseen.contents
        let items = try GetMediaItems(store: store).execute(ids: Array(unseen.ids))
        for item in items where !contents.snapshot.population.includes(item, openFolder: contents.folder) {
            throw CatalogError.mediaItemMoved(item.id)
        }
        if items.count < unseen.ids.count, let gone = unseen.ids.subtracting(items.map(\.id)).first {
            throw CatalogError.mediaItemNotFound(gone)
        }
        return items
    }
}
