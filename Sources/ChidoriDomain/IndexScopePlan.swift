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

    /// Validates that this plan is well-formed before an adapter applies it.
    ///
    /// Domain planners only produce plans that pass, but `IndexScopePlan` can
    /// be constructed by callers and adapters. Every change must be a legal
    /// transition that targets `.indexing`, belongs to `coveredFolderIDs`, and
    /// appears at most once; the plan must cover at least one positive folder.
    public func validateForApplication() throws {
        guard !coveredFolderIDs.isEmpty,
              coveredFolderIDs.allSatisfy({ $0 > 0 }) else {
            throw CatalogError.invalidIndexScopePlan
        }
        var seenFolderIDs = Set<Int64>()
        for change in changes {
            guard change.from.canTransition(to: change.to) else {
                throw CatalogError.invalidIndexTransition(from: change.from, to: change.to)
            }
            guard change.to == .indexing,
                  change.folderID > 0,
                  coveredFolderIDs.contains(change.folderID),
                  seenFolderIDs.insert(change.folderID).inserted else {
                throw CatalogError.invalidIndexScopePlan
            }
        }
    }
}
