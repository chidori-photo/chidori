// Stub entry point for the Folder aggregate; implementation follows tests.

/// A directory in the root-folder tree with its coverage state.
public struct Folder: Hashable, Sendable {
    public let id: Int64
    public let volumeID: Int64
    public let parentID: Int64?
    public let path: RelativePath
    public private(set) var indexState: IndexState

    public init(
        id: Int64,
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) {
        self.id = id
        self.volumeID = volumeID
        self.parentID = parentID
        self.path = path
        self.indexState = indexState
    }

    /// The folder name shown in the UI.
    public var displayName: String {
        path.lastComponent
    }

    /// Whether this folder is the catalog's single root folder.
    public var isRoot: Bool {
        parentID == nil
    }

    /// Applies a legal index-state transition.
    public mutating func transitionIndexState(to next: IndexState) throws {
        throw CatalogError.storageFailure
    }
}
