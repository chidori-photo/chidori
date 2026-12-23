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

    /// - Parameter contents: What the window shows, with the number of the last swap
    ///   from before it was read. Its items don't matter.
    public init(ids: Set<Int64>, in contents: FolderContents) {
        self.ids = ids
        self.contents = contents
    }
}

/// Some unseen items replaced a labeled photo under the same name. Their label is
/// meant for that photo, so a new one would erase it, and nobody has looked at them.
public struct UnseenItemsReplacedLabeledPhotos: Error, Equatable, Sendable {
    public let itemIDs: Set<Int64>

    public init(itemIDs: Set<Int64>) {
        self.itemIDs = itemIDs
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
    /// that has left the view or stands for another photo since the view was read.
    /// - Throws: Also `UnseenItemsReplacedLabeledPhotos`.
    public func execute(
        _ shown: [MediaItem], unseen: UnseenMediaItems? = nil, label: Label?
    ) throws -> [MediaItem] {
        try writer.setMediaItemColorLabels(shown + (unseen.map(read) ?? []), label: label)
    }

    /// Reads the items as they are now. The writer compares them once more, so
    /// whatever changes after this is noticed there.
    private func read(_ unseen: UnseenMediaItems) throws -> [MediaItem] {
        let contents = unseen.contents
        let items = try GetMediaItems(store: store).execute(ids: Array(unseen.ids))
        // Asked only now, so that it has every swap that the items already show.
        let swapped = store.mediaItemSwaps().partners(after: contents.swapNumber)
        for item in items
        where swapped[item.id] != nil
            || !contents.snapshot.population.includes(item, openFolder: contents.folder) {
            throw CatalogError.mediaItemMoved(item.id)
        }
        if items.count < unseen.ids.count, let gone = unseen.ids.subtracting(items.map(\.id)).first {
            throw CatalogError.mediaItemNotFound(gone)
        }
        let replacements = items.filter { $0.replacedPhoto != nil }
        guard replacements.isEmpty else {
            throw UnseenItemsReplacedLabeledPhotos(itemIDs: Set(replacements.map(\.id)))
        }
        return items
    }
}
