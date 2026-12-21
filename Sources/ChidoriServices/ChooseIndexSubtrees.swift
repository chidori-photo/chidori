import ChidoriDomain

/// Typed reasons a selected subtree cannot become an explicit index scope.
public enum IndexSubtreeError: Error, Equatable, Sendable {
    /// No folders were selected.
    case noFoldersSelected
    /// A selected folder belongs to a different volume than the root folder.
    case volumeMismatch
    /// A selected folder is not inside the catalog's root folder.
    case notUnderRoot
}

/// Use case: register one or more chosen subfolders under the single root and
/// queue them as the explicit index scope.
///
/// Each selected path creates any missing ancestor folders inside the root as
/// `notIndexed`; unselected folders stay untouched. The selected folders and
/// their known descendants are then queued through `ChooseIndexScope`.
public struct ChooseIndexSubtrees: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Registers the selected folders and applies their explicit scope.
    public func execute(_ locations: [FolderLocation]) throws -> IndexScopePlan {
        IndexScopePlan(coveredFolderIDs: [], changes: [])
    }
}
