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

    /// Returns the known folder IDs covered by this scope.
    public func coveredFolderIDs(rootID: Int64, folders: [Folder]) throws -> Set<Int64> {
        throw CatalogError.storageFailure
    }

    /// Resolves this scope against the catalog's known folders.
    ///
    /// Selected folders and all their known descendants are transitioned to
    /// `indexing`; unselected folders are never changed. Folders already in
    /// `indexing` stay as they are, avoiding an illegal `indexing -> indexing`
    /// transition. The input tree is validated so corrupt or cyclic rows throw
    /// instead of looping.
    public func plan(rootID: Int64, folders: [Folder]) throws -> IndexScopePlan {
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
        for folder in folders {
            if let parentID = folder.parentID {
                guard parentID != folder.id, byID[parentID] != nil else {
                    throw CatalogError.invalidStoredData
                }
                children[parentID, default: []].append(folder.id)
            } else if folder.id != rootID {
                throw CatalogError.invalidStoredData
            }
        }

        // Every folder must be reachable from the single root; this rejects
        // cycles and orphaned rows before scope traversal.
        let reachable = Self.reachableIDs(from: [rootID], children: children)
        guard reachable.count == byID.count else {
            throw CatalogError.invalidStoredData
        }

        let covered: Set<Int64>
        switch selection {
        case .everything:
            covered = reachable
        case .folders(let selected):
            for id in selected where byID[id] == nil {
                throw CatalogError.folderNotFound(id)
            }
            covered = Self.reachableIDs(from: Array(selected), children: children)
        }

        var changes: [FolderIndexChange] = []
        for id in covered.sorted() {
            guard let folder = byID[id] else {
                continue
            }
            if folder.indexState == .indexing {
                continue
            }
            var updated = folder
            try updated.transitionIndexState(to: .indexing)
            changes.append(FolderIndexChange(folderID: id, from: folder.indexState, to: updated.indexState))
        }
        return IndexScopePlan(coveredFolderIDs: covered, changes: changes)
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
