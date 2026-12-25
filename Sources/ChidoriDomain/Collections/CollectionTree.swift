/// A folder for smart collections and for other such folders. It never holds photos, and
/// rules never name it (decision 0023, section 7).
public struct CollectionFolder: Hashable, Sendable {
    public let id: Int64
    /// The folder it is in, or nil at the top level.
    public let parentID: Int64?
    /// Nil if the stored name can't be read, as in `CollectionReference`.
    public let name: CollectionName?

    public init(id: Int64, parentID: Int64?, name: CollectionName?) {
        self.id = id
        self.parentID = parentID
        self.name = name
    }
}

/// What can be in a collection folder. A folder and a collection can have the same ID, so an
/// ID alone doesn't say which one is meant.
public enum CollectionEntry: Hashable, Sendable {
    case folder(CollectionFolder)
    case collection(CollectionReference)

    public var name: CollectionName? {
        switch self {
        case .folder(let folder): folder.name
        case .collection(let collection): collection.name
        }
    }

    /// The folder it is in, or nil at the top level.
    public var folderID: Int64? {
        switch self {
        case .folder(let folder): folder.parentID
        case .collection(let collection): collection.folderID
        }
    }
}

/// How much deleting a collection folder deletes, for asking the user first.
public struct CollectionFolderDeletionSize: Hashable, Sendable {
    /// The folder and all that are nested in it.
    public let folderCount: Int
    /// The collections in any of them.
    public let collectionCount: Int

    public init(folderCount: Int, collectionCount: Int) {
        self.folderCount = folderCount
        self.collectionCount = collectionCount
    }
}

/// All collection folders, nested without loops, and which collections are in them (domain
/// invariant D20).
///
/// It is built from what the catalog has, and answers whether a change fits. Reading the few
/// folders and collections again for each change is fast, so every rule about names and places
/// is only here.
///
/// Equal names are refused when something changes, not when the tree is built: otherwise a
/// name that something else wrote into the catalog would hide all other collections.
public struct CollectionTree: Equatable, Sendable {
    public let folders: [CollectionFolder]
    public let collections: [CollectionReference]

    public init(folders: [CollectionFolder], collections: [CollectionReference]) throws {
        self.folders = folders
        self.collections = collections
    }

    public func folder(id: Int64) throws -> CollectionFolder { throw CatalogError.storageFailure }

    public func collection(id: Int64) throws -> CollectionReference { throw CatalogError.storageFailure }

    public func checkNew(_ name: CollectionName, inFolder folderID: Int64?) throws {}

    public func checkRename(of entry: CollectionEntry, to name: CollectionName) throws {}

    public func checkMove(of entry: CollectionEntry, toFolder folderID: Int64?) throws {}

    public func deletionSize(of folderID: Int64) throws -> CollectionFolderDeletionSize {
        throw CatalogError.storageFailure
    }

    public func deletionOrder(
        of folderID: Int64, expecting size: CollectionFolderDeletionSize, uses: CollectionUses
    ) throws -> (collectionIDs: [Int64], folderIDs: [Int64]) {
        throw CatalogError.storageFailure
    }
}
