import Foundation
import Observation
import ChidoriDomain
import ChidoriServices

/// The sheet that asks for the name of a collection folder.
@MainActor
@Observable
final class CollectionNaming: Identifiable {
    /// Where the new one goes, or nil for the top level.
    let folderID: Int64?

    init(folderID: Int64?) { self.folderID = folderID }

    /// Why Save is off for this text, or nil if it isn't.
    func problem(with text: String, in tree: CollectionTree?) -> String? { nil }

    /// Why this text couldn't be saved the last time. It can be tried again.
    func failure(of text: String) -> String? { nil }
}

/// Making and deleting folders for smart collections (decision 0023, section 7). Nothing of it is
/// built yet.
extension AppModel {
    func newCollectionFolder(at row: CollectionRowID? = nil) {}
    func saveName(_ typed: String, for naming: CollectionNaming) {}
    func askToDelete(_ entry: CollectionEntry) {}
    func askToDelete(_ folder: CollectionFolder) {}
    func delete(_ deletion: CollectionFolderDeletion) {}
}
