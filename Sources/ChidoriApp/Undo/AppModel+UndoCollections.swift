import ChidoriDomain
import ChidoriServices

/// Changing smart collections and their folders so that it can be undone (decision 0023, section 5).
extension AppModel {
    /// Makes one change to smart collections or their folders. All of them go through here, inside
    /// `afterEarlierChanges`, because only these can be undone.
    ///
    /// - Parameter change: One change of `SmartCollections`. It runs away from the main thread.
    @discardableResult
    func changeCollections(
        _ action: UndoHistory.CollectionAction, using environment: AppEnvironment,
        _ change: @Sendable () throws -> CollectionChange
    ) async throws -> CollectionChange {
        try await makeChange(using: environment) { try $0.changeCollections(action, change) }
    }

    /// Shows what undo or redo did to smart collections or their folders.
    ///
    /// The list shows where it was. What is highlighted there stays so, because the user didn't go
    /// to another row.
    func showUndone(_ change: CollectionChange) async {
        let row = change.entry.row
        let hasOtherRules = change.changesRules
        if hasOtherRules {
            collections.counts.rulesChanged(of: change.id)
        }
        await readCollections()
        switch change {
        case .added, .changed:
            expandsCollections = true
            collections.showNew(row)
            if case .collection(let id) = row {
                // It may have a name and rules again that can be read.
                collections.unopenable.remove(id)
            }
            if hasOtherRules, openContents?.source == .collection(change.id) {
                // Not awaited, because quitting waits for this change.
                Task { await showNewRules() }
            }
        case .deleted:
            if case .collection(let openID) = selectedSource,
               change.records.contains(where: { $0.entry.row == .collection(openID) }) {
                leaveDeletedCollection(openID)
            }
        }
    }
}

extension UndoText {
    /// What undo or redo did to a smart collection or a collection folder, or why it did nothing.
    ///
    /// - Parameter name: That of the step, in quotes.
    static func report(
        _ change: CollectionChange, refusal: CatalogError?, _ name: String, _ direction: UndoDirection
    ) -> String {
        let target = "\(name) for “\(CollectionText.name(change.entry.name))”"
        guard let refusal else {
            return "\(direction == .undo ? "Undid" : "Redid") \(target)."
        }
        return "Couldn't \(direction == .undo ? "undo" : "redo") \(target), because \(reason(refusal, for: change.entry))."
    }

    private static func reason(_ refusal: CatalogError, for entry: CollectionEntry) -> String {
        switch refusal {
        case .smartCollectionInUse(let users):
            "the rules of \(users.map { "“\(CollectionText.name($0.name))”" }.formatted(.list(type: .and))) name "
                + (entry.isFolder ? "a smart collection in it" : "it")
        case .collectionNameTaken(let other):
            "another \(other.isFolder ? "collection folder" : "smart collection") is called “\(CollectionText.name(other.name))” by now"
        case .collectionEntryChanged: "it has changed since"
        case .collectionFolderChanged: "there is something else in it now"
        case .collectionFolderInsideItself: "its former place is inside it now"
        case .collectionFolderNotFound(let id) where entry.isFolder && id == entry.id: "it is gone"
        case .collectionFolderNotFound: "the collection folder that it was in is gone"
        case .smartCollectionNotFound(let id) where !entry.isFolder && id == entry.id: "it is gone"
        case .smartCollectionNotFound: "the rules from before name a smart collection that is gone"
        case .smartCollectionLoop: "it would use itself with the rules from before"
        default: "it no longer fits"
        }
    }
}

extension CollectionChange {
    /// Whether a smart collection has other rules now.
    var changesRules: Bool {
        if case .changed(let before, let after) = self { before.storedRules != after.storedRules } else { false }
    }
}
