import ChidoriDomain

/// Makes events of what `UndoableChanges` did.
extension LoggedEvent {
    /// - Parameter id: `UndoHistory.record` gave it to the change.
    static func changed(
        _ action: UndoHistory.Action, _ change: AnnotationChange, id: Int, in folder: CommonFolder?
    ) -> LoggedEvent {
        let names = keywordNames(action, change)
        let changed = ChangedPhotos(
            action: LoggedAction(action), photoCount: change.photoCount, folder: folder.map(LoggedFolder.init),
            firstChange: id, lastChange: id, keyword: names.keyword, newName: names.newName)
        return switch change {
        case .colorLabels: .labels(changed)
        case .ratings: .ratings(changed)
        case .keywords, .rename: .keywords(changed)
        }
    }

    static func undone(_ result: UndoHistory.Result) -> LoggedEvent { .undo(TakenBackChange(result)) }
    static func redone(_ result: UndoHistory.Result) -> LoggedEvent { .redo(TakenBackChange(result)) }

    /// The names that a change itself knows. Looking up others would take time after each change.
    fileprivate static func keywordNames(
        _ action: UndoHistory.Action, _ change: AnnotationChange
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

private extension TakenBackChange {
    init(_ result: UndoHistory.Result) {
        let change = result.undone.change
        let names = LoggedEvent.keywordNames(result.action, change)
        self.init(
            action: LoggedAction(result.action), photoCount: change.photoCount,
            leftOutCount: result.undone.leftOutCount, changedNothing: change.isEmpty,
            folder: result.folder.map(LoggedFolder.init), change: result.changeID,
            keyword: names.newName ?? names.keyword)
    }
}

extension GrowingChange {
    /// Nil if the change is an entry of its own: one to very many photos, or to the keywords themselves.
    init?(_ action: UndoHistory.Action, _ change: AnnotationChange, view: PhotoSource?, folder: CommonFolder?) {
        guard (1...Self.mostPhotos).contains(change.photoCount) else { return nil }
        switch action {
        case .renameKeyword, .deleteKeyword, .moveKeywords: return nil
        case .setLabel, .removeLabel, .rate, .addKeywords, .removeKeyword: break
        }
        self.init(view: view, itemIDs: change.itemIDs, folder: folder)
    }
}
