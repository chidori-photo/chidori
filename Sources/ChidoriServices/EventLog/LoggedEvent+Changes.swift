import ChidoriDomain

/// Makes events of what `UndoableChanges` did.
extension LoggedEvent {
    /// - Parameter id: `UndoHistory.record` gave it to the change.
    static func changed(
        _ action: UndoHistory.Action, _ change: UndoableChange, id: Int, in folder: CommonFolder?
    ) -> LoggedEvent {
        func photos() -> ChangedPhotos {
            let names = keywordNames(action, change)
            return ChangedPhotos(
                action: LoggedAction(action), photoCount: change.photoCount, folder: folder.map(LoggedFolder.init),
                firstChange: id, lastChange: id, keyword: names.keyword, newName: names.newName)
        }
        return switch change {
        case .colorLabels: .labels(photos())
        case .ratings: .ratings(photos())
        case .keywords, .rename: .keywords(photos())
        case .folderLabels:
            .folderLabels(ChangedFolders(action: LoggedAction(action), folder: folder.map(LoggedFolder.init), change: id))
        case .collections(let change): .collections(ChangedCollection(action: LoggedAction(action), change, id: id))
        }
    }

    static func undone(_ result: UndoHistory.Result) -> LoggedEvent { .undo(TakenBackChange(result)) }
    static func redone(_ result: UndoHistory.Result) -> LoggedEvent { .redo(TakenBackChange(result)) }

    /// The names that a change itself knows. Looking up others would take time after each change.
    fileprivate static func keywordNames(
        _ action: UndoHistory.Action, _ change: UndoableChange
    ) -> (keyword: String?, newName: String?) {
        switch (action, change) {
        case (_, .rename(let rename)):
            (rename.before.text, rename.after.text)
        case (.deleteKeyword, .keywords(let keywords)):
            // The first is the one that the others are nested in. Undoing it creates them again.
            ((keywords.deletedKeywords.first ?? keywords.newKeywords.first)?.name.text, nil)
        default:
            (nil, nil)
        }
    }
}

private extension ChangedCollection {
    init(action: LoggedAction, _ change: CollectionChange, id: Int) {
        let name = change.entry.name?.text
        if case .changed(let before, _) = change, before.entry.name?.text != name {
            self.init(action: action, name: before.entry.name?.text, newName: name, change: id)
        } else {
            self.init(action: action, name: name, change: id)
        }
    }
}

private extension TakenBackChange {
    init(_ result: UndoHistory.Result) {
        let change = result.undone.change
        let collection = if case .collections(let change) = change { change.entry.name?.text } else { String?.none }
        let folderCount = if case .folderLabels(let change) = change { change.folders.count } else { Int?.none }
        let names = LoggedEvent.keywordNames(result.action, change)
        self.init(
            action: LoggedAction(result.action), photoCount: change.photoCount, folderCount: folderCount,
            leftOutCount: result.undone.leftOutCount, changedNothing: change.isEmpty,
            folder: result.folder.map(LoggedFolder.init), change: result.changeID,
            keyword: names.newName ?? names.keyword, collection: collection)
    }
}

extension GrowingChange {
    /// Nil if the change is an entry of its own: one to very many photos, or to the keywords themselves.
    init?(_ action: UndoHistory.Action, _ change: UndoableChange, view: PhotoSource?, folder: CommonFolder?) {
        guard (1...Self.mostPhotos).contains(change.photoCount) else { return nil }
        switch action {
        case .renameKeyword, .deleteKeyword, .moveKeywords, .labelFolders, .collections: return nil
        case .setLabel, .removeLabel, .rate, .addKeywords, .removeKeyword: break
        }
        self.init(view: view, itemIDs: change.itemIDs, folder: folder)
    }
}
