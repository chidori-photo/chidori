/// What the folder tree shows about a folder and everything known inside it.
public enum FolderMark: Hashable, Sendable {
    /// Why the folder itself needs the user's attention.
    public enum Reason: Hashable, Sendable, CaseIterable {
        case missing
        /// The last attempt to read it failed.
        case unreadable
        /// It is `stale`.
        case mayHaveChanged
    }

    /// Nothing known inside is indexed.
    case notIndexed
    /// Some of it is indexed.
    case partlyIndexed
    /// At least one folder is being indexed.
    case indexing
    /// Everything known inside is indexed.
    case indexed
    case needsALook(Reason)
}

/// The marks of a whole folder tree.
public struct FolderTreeMarks: Sendable {
    public init(parentFirst folders: some BidirectionalCollection<Folder>) {
    }

    public func mark(for folder: Folder) -> FolderMark {
        .notIndexed
    }
}
