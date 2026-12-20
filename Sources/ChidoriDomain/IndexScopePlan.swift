/// One folder's index-state change planned by an explicit index scope.
public struct FolderIndexChange: Hashable, Sendable {
    public let folderID: Int64
    public let from: IndexState
    public let to: IndexState

    public init(folderID: Int64, from: IndexState, to: IndexState) {
        self.folderID = folderID
        self.from = from
        self.to = to
    }
}

/// The result of resolving an explicit index scope against the known folders.
public struct IndexScopePlan: Hashable, Sendable {
    public let coveredFolderIDs: Set<Int64>
    public let changes: [FolderIndexChange]

    public init(coveredFolderIDs: Set<Int64>, changes: [FolderIndexChange]) {
        self.coveredFolderIDs = coveredFolderIDs
        self.changes = changes
    }
}
