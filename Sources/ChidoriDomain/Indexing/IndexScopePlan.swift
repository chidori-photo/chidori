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

    /// Validates this plan against the explicit `scope` and current folder tree.
    ///
    /// Coverage is recomputed inside the caller's write transaction so a plan
    /// cannot silently include unselected folders, omit covered descendants,
    /// or wedge a job by skipping a covered folder that still needs to start
    /// indexing. A covered folder whose stored state no longer matches the
    /// planned `from` reports `CatalogError.indexStateConflict`.
    public func validate(for scope: IndexScope, rootID: Int64, folders: [Folder]) throws {
        try validateForApplication()
        let expectedCovered = try scope.coveredFolderIDs(rootID: rootID, folders: folders)
        guard coveredFolderIDs == expectedCovered else {
            throw CatalogError.invalidIndexScopePlan
        }
        var changesByFolderID: [Int64: FolderIndexChange] = [:]
        changesByFolderID.reserveCapacity(changes.count)
        for change in changes {
            changesByFolderID[change.folderID] = change
        }
        for folder in folders where expectedCovered.contains(folder.id) {
            if let change = changesByFolderID[folder.id] {
                guard change.from == folder.indexState else {
                    throw CatalogError.indexStateConflict(
                        folderID: folder.id,
                        expected: change.from,
                        actual: folder.indexState
                    )
                }
            } else {
                guard folder.indexState == .indexing || folder.indexState == .indexed else {
                    throw CatalogError.invalidIndexScopePlan
                }
            }
        }
    }

    /// Checks this plan like `validate(for:rootID:folders:)`, and returns the folders that
    /// queuing a job with it changes.
    ///
    /// Those in the plan start `indexing`. A new job tries every folder again, so an earlier
    /// failure goes. The job leaves out missing folders, but they are chosen like all others in
    /// the scope.
    public func foldersAfterQueuing(
        for scope: IndexScope,
        rootID: Int64,
        folders: [Folder]
    ) throws -> [Folder] {
        try validate(for: scope, rootID: rootID, folders: folders)
        let starting = Set(changes.map(\.folderID))
        let chosen = try scope.folderIDsWithMissing(rootID: rootID, folders: folders)
        // Every folder of the plan is in the scope too.
        var changed: [Folder] = []
        for var folder in folders where chosen.contains(folder.id) {
            let starts = starting.contains(folder.id)
            guard starts || !folder.isChosen else {
                continue
            }
            if starts {
                try folder.transitionIndexState(to: .indexing)
            }
            folder.choose()
            changed.append(folder)
        }
        return changed
    }
}
