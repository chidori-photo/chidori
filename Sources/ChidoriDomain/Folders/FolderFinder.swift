/// Who found a folder on the NAS. Only an index job indexes the folders it finds
/// (domain invariant D19).
public enum FolderFinder: Hashable, Sendable {
    /// An index job that has the folder in its scope.
    case indexJob
    /// Anything else: a rescan, expanding or choosing a folder in the tree, or an index job that
    /// leaves the folder out.
    case other

    /// The state of a folder that nobody knew before.
    public var stateOfNewFolder: IndexState {
        self == .indexJob ? .indexing : .notIndexed
    }
}
