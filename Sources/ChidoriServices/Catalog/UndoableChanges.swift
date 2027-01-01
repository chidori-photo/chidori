import ChidoriDomain

/// Changes the labels, ratings and keywords of photos, the labels of folders, the keywords themselves, and smart
/// collections with their folders, and undoes and redoes that (decision 0021, section 4).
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
    private let keywords: PhotoKeywords
    private let writer: any CatalogWriter
    private let eventLog: EventLog?
    private let newlyAnnotated: @Sendable (_ itemIDs: [Int64]) -> Void
    private var history = UndoHistory()
    private var view: PhotoSource?
    private var changed = ChangedAnnotations()

    /// - Parameter eventLog: Hears of each change, undo and redo once the catalog has it. Nothing here
    ///   waits for it or depends on it (system invariant S10).
    /// - Parameter newlyAnnotated: Called after each change, undo and redo that gave photos a
    ///   label, rating or keyword, with those photos. They need a fingerprint now, so that it follows
    ///   them when they are moved (decision 0017, section 8). It is called in this actor, so
    ///   it has to return at once.
    public init(
        keywords: any KeywordCatalog, writer: any CatalogWriter, eventLog: EventLog?,
        newlyAnnotated: @escaping @Sendable (_ itemIDs: [Int64]) -> Void
    ) {
        self.keywords = PhotoKeywords(catalog: keywords, writer: writer)
        self.writer = writer
        self.eventLog = eventLog
        self.newlyAnnotated = newlyAnnotated
    }

    /// Whether there is something to undo and redo, and what. Every call here can
    /// change it.
    public var state: UndoHistory.State { history.state }

    /// The number of the change that `undo` would take back (`UndoHistory.newestStep`).
    public var newestStep: Int? { history.newestStep }

    /// What has changed since this was asked last, undo and redo included.
    public func takeChanged() -> ChangedAnnotations {
        defer { changed = ChangedAnnotations() }
        return changed
    }

    /// Makes one change.
    ///
    /// - Parameter view: What the user has open. For the event log, where going through the photos of
    ///   one view is one entry.
    public func make<Result: Sendable>(
        in view: PhotoSource? = nil, _ change: @Sendable (isolated UndoableChanges) throws -> Result
    ) rethrows -> Result {
        self.view = view
        return try change(self)
    }

    /// Sets or clears the labels of all these photos or of none
    /// (`CatalogWriter.setMediaItemColorLabels`). `shown` are the photos as the user saw them.
    public func setColorLabels(_ shown: [MediaItem], label: Label?) throws -> [MediaItem] {
        let (items, change) = try writer.setMediaItemColorLabels(shown, label: label)
        record(label.map(UndoHistory.Action.setLabel) ?? .removeLabel, .colorLabels(change), in: CommonFolder(of: shown))
        return items
    }

    /// Sets or clears the labels of folders, one after the other, as one step. Stops at the first one that
    /// fails. Those before it keep their new label, and undo takes that back.
    ///
    /// - Returns: How many of the folders have the label now, what changed, and why it stopped.
    /// - Throws: Why it stopped, if no folder got the label.
    public func setFolderLabels(
        _ folderIDs: [Int64], label: Label?
    ) throws -> (count: Int, change: FolderLabelChange, failure: (any Error)?) {
        var (count, failure, place) = (0, (any Error)?.none, CommonFolder?.none)
        var changed: [FolderLabelChange.Folder] = []
        for id in folderIDs {
            do {
                let (folder, before) = try writer.setFolderColorLabel(folderID: id, label: label)
                count += 1
                guard before != label else { continue }
                let own = CommonFolder(id: id, path: folder.path)
                place = changed.isEmpty ? own : place?.shared(with: own)
                changed.append(.init(folderID: id, before: before, after: label))
            } catch {
                failure = error
                break
            }
        }
        if count == 0, let failure { throw failure }
        let change = FolderLabelChange(folders: changed)
        record(.labelFolders(label, count: changed.count), .folderLabels(change), in: place)
        return (count, change, failure)
    }

    /// Rates or rejects photos, or removes their ratings: all of them or none
    /// (`CatalogWriter.setMediaItemRatings`). `shown` is as for labels.
    ///
    /// Unsupported files get no rating. The change says how many were left out.
    public func setRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        let result = try writer.setMediaItemRatings(shown, rating: rating)
        record(.rate(rating), .ratings(result.change), in: CommonFolder(of: shown))
        return result
    }

    /// Adds keywords like `PhotoKeywords.add`. What it moves for that is part of the same step.
    public func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove] = [], to shown: [MediaItem]
    ) throws -> KeywordChange {
        let change = try keywords.add(choices, moving: moves, to: shown)
        let count = Set(change.photos.lazy.flatMap(\.keywordIDs)).count
        record(
            change.moves.isEmpty ? .addKeywords(count: count) : .moveKeywords(count: change.moves.count),
            .keywords(change), in: CommonFolder(of: shown))
        return change
    }

    /// Takes a keyword away like `PhotoKeywords.remove`.
    public func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        let change = try keywords.remove(keywordID, from: shown)
        record(.removeKeyword, .keywords(change), in: CommonFolder(of: shown))
        return change
    }

    /// Renames a keyword like `PhotoKeywords.rename`.
    public func renameKeyword(_ keywordID: Int64, to typed: String) throws -> KeywordRename {
        let rename = try keywords.rename(keywordID, to: typed)
        record(.renameKeyword, .rename(rename))
        return rename
    }

    /// Moves a keyword like `PhotoKeywords.move`.
    public func moveKeyword(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange {
        let change = try keywords.move(keywordID, into: parentID)
        record(.moveKeywords(count: 1), .keywords(change))
        return change
    }

    /// Deletes a keyword like `PhotoKeywords.delete`.
    public func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        let change = try keywords.delete(keywordID)
        record(.deleteKeyword, .keywords(change))
        return change
    }

    /// Changes smart collections or their folders.
    ///
    /// - Parameter change: One change of `SmartCollections`.
    public func changeCollections(
        _ action: UndoHistory.CollectionAction, _ change: () throws -> CollectionChange
    ) rethrows -> CollectionChange {
        let change = try change()
        record(.collections(action, isFolder: change.entry.isFolder), .collections(change))
        return change
    }

    /// Undoes the newest change, or returns nil if there is none. If it throws, nothing
    /// has changed, and the change can still be undone.
    ///
    /// Afterwards, read `itemIDs` of the change that it returns again to show them.
    public func undo() throws -> UndoHistory.Result? {
        let result = try history.undo(writer.undo)
        if let result {
            note(result.undone.change)
            eventLog?.record(.undone(result))
        }
        return result
    }

    /// Does the change again that was undone last, in the same way.
    public func redo() throws -> UndoHistory.Result? {
        let result = try history.redo(writer.undo)
        if let result {
            note(result.undone.change)
            eventLog?.record(.redone(result))
        }
        return result
    }

    /// Every new change ends here, once the catalog has it.
    ///
    /// - Parameter place: Where the photos or folders are, for the event log. `@autoclosure` makes a
    ///   function of it, so nobody looks for it if it isn't needed.
    private func record(
        _ action: UndoHistory.Action, _ change: UndoableChange, in place: @autoclosure () -> CommonFolder? = nil
    ) {
        let folder = eventLog == nil || change.isEmpty ? nil : place()
        let id = history.record(action, change, in: folder)
        note(change)
        if let id {
            eventLog?.record(
                .changed(action, change, id: id, in: folder),
                growing: GrowingChange(action, change, view: view, folder: folder))
        }
    }

    /// For undo and redo too.
    private func note(_ change: UndoableChange) {
        changed.add(change)
        let itemIDs = change.itemIDsWithNewAnnotation
        if !itemIDs.isEmpty {
            newlyAnnotated(itemIDs)
        }
    }
}
