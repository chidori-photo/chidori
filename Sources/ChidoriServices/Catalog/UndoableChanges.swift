import ChidoriDomain

/// Changes the labels and keywords of photos and the keywords themselves, and undoes and redoes that
/// (decision 0021, section 4).
///
/// The window makes every such change here, because only these can be undone. An actor
/// does one thing at a time, away from the main thread. Writing a change to the catalog
/// and remembering it is one step without an `await` in between, so the history always
/// has the order in which the catalog was changed.
///
/// There is one for the whole time that chidori runs. Refreshing the window or
/// rescanning changes nothing in it: whether a photo is still the same is only compared
/// when a change is undone.
public actor UndoableChanges {
    private let labels: SetMediaItemColorLabels
    private let keywords: PhotoKeywords
    private let writer: any CatalogWriter
    private var history = UndoHistory()

    public init(
        store: any CatalogStore, keywords: any KeywordCatalog, writer: any CatalogWriter,
        newlyAnnotated: @escaping @Sendable (_ itemIDs: [Int64]) -> Void
    ) {
        labels = SetMediaItemColorLabels(store: store, writer: writer)
        self.keywords = PhotoKeywords(catalog: keywords, writer: writer)
        self.writer = writer
    }

    /// Whether there is something to undo and redo, and what. Every call here can
    /// change it.
    public var state: UndoHistory.State { history.state }

    /// Sets or clears labels like `SetMediaItemColorLabels.execute`.
    public func setColorLabels(
        _ shown: [MediaItem], unseen: UnseenMediaItems? = nil, label: Label?
    ) throws -> [MediaItem] {
        let (items, change) = try labels.change(shown, unseen: unseen, label: label)
        history.record(label.map(UndoHistory.Action.setLabel) ?? .removeLabel, .colorLabels(change))
        return items
    }

    /// Adds keywords like `PhotoKeywords.add`. What it moves for that is part of the same step.
    public func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove] = [], to shown: [MediaItem]
    ) throws -> KeywordChange {
        let change = try keywords.add(choices, moving: moves, to: shown)
        let count = Set(change.photos.lazy.flatMap(\.keywordIDs)).count
        history.record(
            change.moves.isEmpty ? .addKeywords(count: count) : .moveKeywords(count: change.moves.count),
            .keywords(change))
        return change
    }

    /// Takes a keyword away like `PhotoKeywords.remove`.
    public func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        let change = try keywords.remove(keywordID, from: shown)
        history.record(.removeKeyword, .keywords(change))
        return change
    }

    /// Renames a keyword like `PhotoKeywords.rename`.
    public func renameKeyword(_ keywordID: Int64, to typed: String) throws -> KeywordRename {
        let rename = try keywords.rename(keywordID, to: typed)
        history.record(.renameKeyword, .rename(rename))
        return rename
    }

    /// Deletes a keyword like `PhotoKeywords.delete`.
    public func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        let change = try keywords.delete(keywordID)
        history.record(.deleteKeyword, .keywords(change))
        return change
    }

    /// Undoes the newest change, or returns nil if there is none. If it throws, nothing
    /// has changed, and the change can still be undone.
    ///
    /// Afterwards, read `itemIDs` of the change that it returns again to show them, and
    /// pass its `itemIDsWithNewAnnotation` to `CatalogIndexer.readFingerprints(ofItems:)`.
    public func undo() throws -> UndoHistory.Result? {
        try history.undo(writer.undo)
    }

    /// Does the change again that was undone last, in the same way.
    public func redo() throws -> UndoHistory.Result? {
        try history.redo(writer.undo)
    }
}
