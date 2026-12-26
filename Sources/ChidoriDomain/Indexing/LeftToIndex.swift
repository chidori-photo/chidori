/// What of the library isn't indexed. The message after a job, the button that the toolbar
/// suggests and the details all go by this, so that they never say different things.
///
/// The user indexes the library in groups of folders and can't choose the root folder itself
/// (decision 0015). So that one never counts as a folder to choose.
public enum LeftToIndex: Hashable, Sendable {
    /// The whole library is indexed, also the root folder itself.
    case nothing
    /// There are folders that the user can choose, or may be: nobody has looked yet which ones
    /// are in the root folder.
    case folders
    /// Only the root folder itself, which has this name. It was never completely indexed, so
    /// nobody knows whether photos are directly in it.
    case onlyDirectlyInRoot(name: String)
    /// Only folders that couldn't be read or that may have changed. Choosing them again
    /// doesn't help.
    case onlyProblems

    /// - Parameters:
    ///   - hasFoldersToChoose: Whether any folder `isLeftToChoose`.
    ///   - unindexedCount: How many folders aren't indexed, with the root folder and without
    ///     missing ones.
    init(root: Folder, hasFoldersToChoose: Bool, unindexedCount: Int) {
        if hasFoldersToChoose || root.indexState != .indexed && !root.subfoldersKnown {
            self = .folders
        } else if unindexedCount == 0 {
            self = .nothing
        } else if unindexedCount == 1, root.wasNeverFinished, root.failure == nil {
            self = .onlyDirectlyInRoot(name: root.displayName)
        } else {
            self = .onlyProblems
        }
    }
}
