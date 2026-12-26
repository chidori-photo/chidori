/// What of the library isn't indexed. The message after a job, the button that the toolbar
/// suggests and the details all go by this, so that they never say different things.
///
/// The user indexes the library in groups of folders and can't choose the root folder itself
/// (decision 0015). So that one never counts as a folder to choose.
public enum LeftToIndex: Hashable, Sendable {
    /// The whole library is indexed.
    case nothing
    /// There are folders that the user can choose, or may be: nobody has looked yet which ones
    /// are in the root folder.
    case folders
    /// Only what is directly in the root folder, which has this name.
    case onlyDirectlyInRoot(name: String)
    /// Only folders that couldn't be read or that may have changed. Choosing them again
    /// doesn't help.
    case onlyProblems

    /// - Parameters:
    ///   - hasFoldersToChoose: Whether any folder `isLeftToChoose`.
    ///   - rootHasItems: Whether the catalog has anything that isn't missing directly in the root
    ///     folder.
    ///   - indexedCount: How many folders are indexed.
    ///   - unindexedCount: How many aren't, without missing ones. Both can include the root
    ///     folder.
    init(
        root: Folder, hasFoldersToChoose: Bool, rootHasItems: Bool, indexedCount: Int, unindexedCount: Int
    ) {
        let isRootIndexed = root.indexState == .indexed
        guard !hasFoldersToChoose, isRootIndexed || root.subfoldersKnown else {
            self = .folders
            return
        }
        guard indexedCount > 0, unindexedCount == (isRootIndexed ? 0 : 1), root.failure == nil else {
            self = .onlyProblems
            return
        }
        if isRootIndexed || !rootHasItems {
            self = .nothing
        } else {
            self = root.wasNeverFinished ? .onlyDirectlyInRoot(name: root.displayName) : .onlyProblems
        }
    }
}
