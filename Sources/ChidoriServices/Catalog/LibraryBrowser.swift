import ChidoriDomain

/// One folder row in the library browser, with its nesting depth.
public struct LibraryFolderRow: Equatable, Sendable {
    public let folder: Folder
    public let depth: Int

    public init(folder: Folder, depth: Int) {
        self.folder = folder
        self.depth = depth
    }
}

/// Use case: list the known folder tree parent-first for browsing.
///
/// Rows are ordered root first, then children by canonical path at each level,
/// with each row's depth for indentation. A missing folder is left out unless it
/// or something inside it has a color label or items. Corrupt, duplicate, orphaned or
/// cyclic stored trees throw `CatalogError.invalidStoredData`.
public struct GetLibraryFolders: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute() throws -> [LibraryFolderRow] {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        let folders = try store.folders()
        var byID: [Int64: Folder] = [:]
        byID.reserveCapacity(folders.count)
        var canonicalKeys = Set<String>()
        for folder in folders {
            let canonicalIdentity = "\(folder.volumeID)|\(folder.path.canonicalKey)"
            guard folder.id > 0,
                  byID[folder.id] == nil,
                  canonicalKeys.insert(canonicalIdentity).inserted else {
                throw CatalogError.invalidStoredData
            }
            byID[folder.id] = folder
        }
        guard let rootFolder = byID[root.id],
              rootFolder.parentID == nil,
              rootFolder.volumeID == root.volumeID,
              rootFolder.path.canonicalKey == root.path.canonicalKey else {
            throw CatalogError.invalidStoredData
        }

        var children: [Int64: [Folder]] = [:]
        for folder in folders {
            if let parentID = folder.parentID {
                guard parentID > 0,
                      parentID != folder.id,
                      let parent = byID[parentID],
                      parent.volumeID == folder.volumeID,
                      folder.path.isDirectChild(of: parent.path) else {
                    throw CatalogError.invalidStoredData
                }
                children[parentID, default: []].append(folder)
            } else if folder.id != root.id {
                throw CatalogError.invalidStoredData
            }
        }
        for key in children.keys {
            children[key]?.sort { $0.path.isBeforeInTree($1.path) }
        }

        // Iterative depth-first walk: no recursion depth limit from untrusted
        // folder trees, and every folder must be reachable exactly once.
        var rows: [LibraryFolderRow] = []
        rows.reserveCapacity(folders.count)
        var stack: [(folder: Folder, depth: Int)] = [(rootFolder, 0)]
        while let next = stack.popLast() {
            rows.append(LibraryFolderRow(folder: next.folder, depth: next.depth))
            let nextChildren = children[next.folder.id] ?? []
            for child in nextChildren.reversed() {
                stack.append((child, next.depth + 1))
            }
        }
        guard rows.count == folders.count else {
            throw CatalogError.invalidStoredData
        }
        return try removingForgottenFolders(from: rows)
    }

    /// Leaves out missing folders that hold nothing worth keeping. Everything
    /// inside a missing folder is missing too.
    private func removingForgottenFolders(from rows: [LibraryFolderRow]) throws -> [LibraryFolderRow] {
        guard rows.contains(where: \.folder.isMissing) else {
            return rows
        }
        // Going backward reaches every folder before its parent.
        var kept = try store.missingFolderIDsWithItems()
        for row in rows.reversed() where row.folder.isMissing {
            if row.folder.colorLabel != nil {
                kept.insert(row.folder.id)
            }
            if kept.contains(row.folder.id), let parentID = row.folder.parentID {
                kept.insert(parentID)
            }
        }
        return rows.filter { !$0.folder.isMissing || kept.contains($0.folder.id) }
    }
}

/// One folder and the media items currently cataloged inside it.
public struct FolderContents: Equatable, Sendable {
    public let folder: Folder
    public let snapshot: MediaIDSnapshot
    public let items: [MediaItem]
    /// Whether the subfolders have photos or videos. Nil if nobody looked, because only the
    /// text for an empty folder says so (`CatalogStore.photosInSubfolders(ofEmpty:)`).
    public let hasPhotosInSubfolders: Bool?

    public init(
        folder: Folder, snapshot: MediaIDSnapshot, items: [MediaItem], hasPhotosInSubfolders: Bool? = nil
    ) {
        self.folder = folder
        self.snapshot = snapshot
        self.items = items
        self.hasPhotosInSubfolders = hasPhotosInSubfolders
    }
}

/// Use case: read a folder and its currently cataloged items.
///
/// Items are ordered by `sortOrder` (filename by default) so partial results
/// stay stable while indexing continues. A missing folder throws
/// `CatalogError.folderNotFound`.
public struct GetFolderContents: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute(
        folderID: Int64,
        sortOrder: StoredSortOrder = .filename
    ) throws -> FolderContents {
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        let items = try store.mediaItems(inFolder: folderID)
        let sorted = FolderSort.sorted(items, by: sortOrder)
        let snapshot = try MediaIDSnapshot(
            folderID: folder.id,
            itemIDs: sorted.map(\.id)
        )
        return FolderContents(folder: folder, snapshot: snapshot, items: sorted)
    }
}

/// A folder and the immutable item-ID snapshot for its grid and filmstrip.
public struct FolderIDSnapshot: Equatable, Sendable {
    public let folder: Folder
    public let snapshot: MediaIDSnapshot

    public init(folder: Folder, snapshot: MediaIDSnapshot) throws {
        guard folder.id > 0, snapshot.population.source == .folder(folder.id) else {
            throw CatalogError.invalidIDSnapshot
        }
        self.folder = folder
        self.snapshot = snapshot
    }
}

/// Use case: read a folder and the ordered immutable item ID snapshot.
///
/// IDs come from the catalog store already ordered by `sortOrder` (canonical
/// filename then item ID by default). Corrupt stored IDs map to
/// `CatalogError.invalidStoredData`.
public struct GetFolderIDSnapshot: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute(
        folderID: Int64,
        sortOrder: StoredSortOrder = .filename
    ) throws -> FolderIDSnapshot {
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        let ids = try store.mediaItemIDs(inFolder: folderID, sortedBy: sortOrder)
        do {
            let snapshot = try MediaIDSnapshot(folderID: folderID, itemIDs: ids)
            return try FolderIDSnapshot(folder: folder, snapshot: snapshot)
        } catch CatalogError.invalidIDSnapshot {
            throw CatalogError.invalidStoredData
        }
    }
}

/// Use case: load a folder's full ID snapshot and one sorted page of media
/// item models for the grid/filmstrip.
public struct GetFolderContentsPage: Sendable {
    private let store: any CatalogStore
    private let pageSize: Int

    public init(store: any CatalogStore, pageSize: Int = 512) {
        self.store = store
        self.pageSize = max(1, pageSize)
    }

    public func execute(
        folderID: Int64,
        sortOrder: StoredSortOrder = .filename
    ) throws -> FolderContents {
        let result = try GetFolderIDSnapshot(store: store).execute(
            folderID: folderID,
            sortOrder: sortOrder
        )
        return try firstPage(of: result.snapshot, in: result.folder)
    }

    /// Loads the first page for an order that already exists, such as that of an
    /// ordering session. It may also have the items of subfolders.
    ///
    /// - Throws: `CatalogError.invalidIDSnapshot` if it isn't that of a folder.
    public func execute(showing snapshot: MediaIDSnapshot) throws -> FolderContents {
        guard case .folder(let folderID) = snapshot.population.source else {
            throw CatalogError.invalidIDSnapshot
        }
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        return try firstPage(of: snapshot, in: folder)
    }

    /// The items of the first page of any order. Those that are gone from the catalog are
    /// left out.
    public func items(showing snapshot: MediaIDSnapshot) throws -> [MediaItem] {
        try GetMediaItems(store: store).execute(ids: Array(snapshot.itemIDs.prefix(pageSize)))
    }

    private func firstPage(
        of snapshot: MediaIDSnapshot,
        in folder: Folder
    ) throws -> FolderContents {
        let items = try items(showing: snapshot).filter {
            snapshot.population.includes($0, in: .folder(folder))
        }
        // Read together with the folder, so that its text is right from the first moment.
        let looksInside = snapshot.isEmpty && !snapshot.population.includesSubfolders
        return FolderContents(
            folder: folder, snapshot: snapshot, items: items,
            hasPhotosInSubfolders: looksInside ? try store.photosInSubfolders(ofEmpty: folder) : nil)
    }
}

/// Use case: read media item models for requested snapshot IDs, preserving
/// the requested order and skipping IDs that are no longer in the catalog. For
/// many items, it also tells which labels and ratings they have, without reading each.
public struct GetMediaItems: Sendable {
    private let store: any CatalogStore

    public init(store: any CatalogStore) {
        self.store = store
    }

    public func execute(ids: [Int64]) throws -> [MediaItem] {
        guard !ids.isEmpty else {
            return []
        }
        for id in ids where id <= 0 {
            throw CatalogError.invalidMediaItem
        }
        let unique = Array(Set(ids))
        let fetched = try store.mediaItems(ids: unique)
        var byID: [Int64: MediaItem] = [:]
        byID.reserveCapacity(fetched.count)
        for item in fetched {
            byID[item.id] = item
        }
        return ids.compactMap { byID[$0] }
    }

    /// The different color labels of these items, where nil stands for no label.
    public func colorLabels(of ids: Set<Int64>) throws -> Set<Label?> {
        try store.colorLabels(ofItems: ids)
    }

    /// The different ratings of these items, without those that can't get one and have none.
    public func ratings(of ids: Set<Int64>) throws -> Set<Rating> {
        try store.ratings(ofItems: ids)
    }
}
