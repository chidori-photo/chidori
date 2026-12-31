/// The part of the root folder the user chose to index (decision 0015).
///
/// A scope is either the whole root (`everything`) or one or more selected
/// folders and their known descendants. The type cannot represent an empty or
/// non-positive selection, so invalid scopes fail at construction.
public struct IndexScope: Hashable, Sendable {
    private enum Selection: Hashable, Sendable {
        case everything
        case folders(Set<Int64>)
    }

    private let selection: Selection

    private init(selection: Selection) {
        self.selection = selection
    }

    /// Index the whole root and every known descendant.
    public static let everything = IndexScope(selection: .everything)

    /// Index one or more selected folders and their known descendants.
    /// - Throws: `CatalogError.invalidIndexScope` when no positive folder IDs
    ///   are supplied.
    public static func folders(_ folderIDs: [Int64]) throws -> IndexScope {
        let ids = Set(folderIDs)
        guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 }) else {
            throw CatalogError.invalidIndexScope
        }
        return IndexScope(selection: .folders(ids))
    }

    /// The folders that chidori indexes by itself, or nil if there are none:
    /// chosen folders that were never completely indexed.
    ///
    /// Failed and missing folders and everything inside them are left out. A
    /// failed folder waits for the user, and a missing one can't be read.
    ///
    /// A scope covers everything inside its folders, so it doesn't name those inside another one of
    /// them. Otherwise there could be thousands, and saving the job would take long.
    public static func automatic(rootID: Int64, folders: [Folder]) throws -> IndexScope? {
        let tree = try validatedTree(rootID: rootID, folders: folders)
        let failed = reachableIDs(
            from: folders.filter { $0.failure != nil }.map(\.id),
            children: tree.children
        )
        let ids = folders
            .filter { $0.needsFirstIndexing && !tree.missing.contains($0.id) && !failed.contains($0.id) }
            .map(\.id)
        let inside = reachableIDs(from: ids.flatMap { tree.children[$0] ?? [] }, children: tree.children)
        return ids.isEmpty ? nil : try .folders(ids.filter { !inside.contains($0) })
    }

    /// True when the scope covers the whole root.
    public var isEverything: Bool {
        selection == .everything
    }

    /// The selected folder IDs; empty for `everything`.
    public var selectedFolderIDs: Set<Int64> {
        switch selection {
        case .everything:
            return []
        case .folders(let ids):
            return ids
        }
    }

    /// Returns the known folder IDs covered by this scope. Missing folders and
    /// everything inside them are never covered.
    ///
    /// The folder tree must be a valid single-root tree with every folder
    /// reachable from `rootID`; corrupt, cyclic, duplicate or orphaned rows
    /// throw `CatalogError.invalidStoredData` instead of looping.
    public func coveredFolderIDs(rootID: Int64, folders: [Folder]) throws -> Set<Int64> {
        let tree = try Self.validatedTree(rootID: rootID, folders: folders)
        return try coveredIDs(in: tree)
    }

    /// Returns the known folder IDs in this scope, with missing ones. Choosing
    /// folders and abandoning a job are about all of them, because a chosen
    /// folder is indexed when it comes back.
    public func folderIDsWithMissing(rootID: Int64, folders: [Folder]) throws -> Set<Int64> {
        let tree = try Self.validatedTree(rootID: rootID, folders: folders)
        return isEverything
            ? tree.reachable
            : Self.reachableIDs(from: Array(selectedFolderIDs), children: tree.children)
    }

    /// Returns the folders a job over this scope must index when it starts or
    /// resumes, except those that are already `indexing`.
    ///
    /// Folders that failed during the job, and everything inside them, are left
    /// out. Otherwise the same bad folders would stop the job every time. A
    /// failed folder outside the scope doesn't count: the user may have chosen
    /// one of its subfolders on purpose.
    public func folderIDsToResume(rootID: Int64, folders: [Folder]) throws -> Set<Int64> {
        let tree = try Self.validatedTree(rootID: rootID, folders: folders)
        let covered = try coveredIDs(in: tree)
        let failed = covered.filter { tree.byID[$0]?.failure != nil }
        return covered
            .subtracting(Self.reachableIDs(from: Array(failed), children: tree.children))
            .filter { id in
                let state = tree.byID[id]?.indexState
                return state == .notIndexed || state == .stale
            }
    }

    /// Resolves this scope against the catalog's known folders.
    ///
    /// Selected folders and all their known descendants are transitioned to
    /// `indexing`; unselected folders are never changed. Folders already in
    /// `indexing` stay as they are, avoiding an illegal `indexing -> indexing`
    /// transition.
    public func plan(rootID: Int64, folders: [Folder]) throws -> IndexScopePlan {
        try plan(rootID: rootID, folders: folders, skipIndexed: false)
    }

    /// Plans indexing for only the folders in this scope that still need work.
    ///
    /// Folders already `indexed` or `indexing` are covered by the job but left
    /// in their current state, so choosing "Index Remaining" never redoes
    /// completed folders. `notIndexed` and `stale` folders transition to
    /// `indexing`.
    public func planRemaining(rootID: Int64, folders: [Folder]) throws -> IndexScopePlan {
        try plan(rootID: rootID, folders: folders, skipIndexed: true)
    }

    private func plan(
        rootID: Int64,
        folders: [Folder],
        skipIndexed: Bool
    ) throws -> IndexScopePlan {
        let tree = try Self.validatedTree(rootID: rootID, folders: folders)
        let covered = try coveredIDs(in: tree)

        var changes: [FolderIndexChange] = []
        for id in covered.sorted() {
            guard let folder = tree.byID[id] else {
                continue
            }
            if folder.indexState == .indexing {
                continue
            }
            if skipIndexed && folder.indexState == .indexed {
                continue
            }
            var updated = folder
            try updated.startIndexing()
            changes.append(FolderIndexChange(folderID: id, from: folder.indexState, to: updated.indexState))
        }
        return IndexScopePlan(coveredFolderIDs: covered, changes: changes)
    }

    /// The validated folder tree: all folders keyed by ID, child links, and
    /// the IDs reachable from the single root.
    private struct FolderTree {
        let byID: [Int64: Folder]
        let children: [Int64: [Int64]]
        let reachable: Set<Int64>
        /// The missing folders and everything inside them.
        let missing: Set<Int64>
    }

    private static func validatedTree(rootID: Int64, folders: [Folder]) throws -> FolderTree {
        var byID: [Int64: Folder] = [:]
        byID.reserveCapacity(folders.count)
        for folder in folders {
            guard byID[folder.id] == nil else {
                throw CatalogError.invalidStoredData
            }
            byID[folder.id] = folder
        }
        guard let root = byID[rootID], root.isRoot else {
            throw CatalogError.rootFolderNotFound
        }

        var children: [Int64: [Int64]] = [:]
        // Only a folder with ID 1 has no parent, so there is just one root folder.
        for folder in folders {
            guard let parentID = folder.parentID else {
                continue
            }
            guard byID[parentID] != nil else {
                throw CatalogError.invalidStoredData
            }
            children[parentID, default: []].append(folder.id)
        }

        // Every folder must be reachable from the single root; this rejects
        // cycles and orphaned rows before scope traversal.
        let reachable = reachableIDs(from: [rootID], children: children)
        guard reachable.count == byID.count else {
            throw CatalogError.invalidStoredData
        }
        let missing = reachableIDs(
            from: folders.filter(\.isMissing).map(\.id),
            children: children
        )
        return FolderTree(byID: byID, children: children, reachable: reachable, missing: missing)
    }

    private func coveredIDs(in tree: FolderTree) throws -> Set<Int64> {
        switch selection {
        case .everything:
            return tree.reachable.subtracting(tree.missing)
        case .folders(let selected):
            for id in selected where tree.byID[id] == nil {
                throw CatalogError.folderNotFound(id)
            }
            return Self.reachableIDs(from: Array(selected), children: tree.children)
                .subtracting(tree.missing)
        }
    }

    /// Returns the IDs reachable by following child links from `starts`.
    /// The `seen` set makes cyclic input terminate.
    private static func reachableIDs(from starts: [Int64], children: [Int64: [Int64]]) -> Set<Int64> {
        var seen = Set<Int64>()
        var stack = starts
        while let id = stack.popLast() {
            guard seen.insert(id).inserted else {
                continue
            }
            if let kids = children[id] {
                stack.append(contentsOf: kids)
            }
        }
        return seen
    }
}
