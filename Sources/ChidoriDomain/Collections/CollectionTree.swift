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

    public var isFolder: Bool { if case .folder = self { true } else { false } }

    public var id: Int64 {
        switch self {
        case .folder(let folder): folder.id
        case .collection(let collection): collection.id
        }
    }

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

/// Where something goes that is put into another place. A type, so that nil can mean that it stays
/// where it is.
public struct CollectionDestination: Hashable, Sendable {
    /// The collection folder that it goes into, or nil for the top level.
    public let folderID: Int64?

    public init(folderID: Int64?) { self.folderID = folderID }
}

/// What deleting a collection folder deletes, for asking the user first.
///
/// The IDs and not only how many there are: with one more and one less, the numbers would be the
/// same, but something else would go. IDs are never used again.
public struct CollectionFolderContents: Hashable, Sendable {
    /// The folder and all that are nested in it.
    public let folderIDs: Set<Int64>
    /// The collections in any of them.
    public let collectionIDs: Set<Int64>

    public init(folderIDs: Set<Int64>, collectionIDs: Set<Int64>) {
        self.folderIDs = folderIDs
        self.collectionIDs = collectionIDs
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
    /// Each one after the folder it is in.
    public let folders: [CollectionFolder]
    public let collections: [CollectionReference]
    /// The name of each entry as it is compared. One that isn't here takes no name.
    private let comparedNames: [CollectionEntry: String]

    /// A tree in which every name is compared as it is now.
    ///
    /// - Throws: As the other one.
    public init(folders: [CollectionFolder], collections: [CollectionReference]) throws {
        let entries = folders.map(CollectionEntry.folder) + collections.map(CollectionEntry.collection)
        let comparedNames = entries.compactMap { entry in entry.name.map { (entry, $0.canonicalText) } }
        try self.init(
            folders: folders, collections: collections,
            // Equal entries have equal names. The other `init` refuses them.
            comparedNames: Dictionary(comparedNames) { first, _ in first })
    }

    /// - Parameter comparedNames: `CollectionName.canonicalText` of each entry, as the catalog
    ///   stored it. Only this decides which names are taken, because SQLite compares it too.
    ///   If something else changed a name, so that it can't be read, its entry still takes the
    ///   one it had.
    /// - Throws: `CatalogError.invalidCollectionTree` if a folder is inside itself, two have
    ///   the same ID, or something is in a folder that isn't there.
    public init(
        folders: [CollectionFolder], collections: [CollectionReference], comparedNames: [CollectionEntry: String]
    ) throws {
        let nested = Dictionary(grouping: folders, by: \.parentID)
        // Goes down from the top level. A loop, and what is inside it, is never reached.
        var reached = nested[nil] ?? []
        var next = 0
        while next < reached.count {
            reached += nested[reached[next].id] ?? []
            next += 1
            // Two folders with one ID would each count what is in it.
            guard reached.count <= folders.count else { throw CatalogError.invalidCollectionTree }
        }
        let ids = Set(reached.map(\.id))
        guard ids.count == folders.count,
              collections.allSatisfy({ $0.folderID.map(ids.contains) ?? true })
        else { throw CatalogError.invalidCollectionTree }
        self.folders = reached
        self.collections = collections
        self.comparedNames = comparedNames
    }

    /// - Throws: `CatalogError.collectionFolderNotFound`.
    public func folder(id: Int64) throws -> CollectionFolder {
        guard let folder = folders.first(where: { $0.id == id }) else {
            throw CatalogError.collectionFolderNotFound(id)
        }
        return folder
    }

    /// - Throws: `CatalogError.smartCollectionNotFound`.
    public func collection(id: Int64) throws -> CollectionReference {
        guard let collection = collections.first(where: { $0.id == id }) else {
            throw CatalogError.smartCollectionNotFound(id)
        }
        return collection
    }

    /// This folder and those that it is in, from the top level on. Empty for the top level, and if
    /// the folder isn't in the tree.
    public func path(ofFolder folderID: Int64?) -> [CollectionFolder] {
        var path: [CollectionFolder] = []
        var next = folderID
        // The tree has no loops.
        while let folder = folders.first(where: { $0.id == next }) {
            path.append(folder)
            next = folder.parentID
        }
        return path.reversed()
    }

    // MARK: Names and places

    /// Checks that a new folder or collection can have this name in this folder, or at the top
    /// level for nil.
    ///
    /// - Throws: `CatalogError.collectionNameTaken` or `collectionFolderNotFound`.
    public func checkNew(_ name: CollectionName, inFolder folderID: Int64?) throws {
        if let folderID { _ = try folder(id: folderID) }
        try checkFree(name.canonicalText, inFolder: folderID, for: nil)
    }

    /// Checks that a folder or collection of this tree can have another name. Another spelling
    /// of its own is fine.
    ///
    /// - Throws: `CatalogError.collectionNameTaken`.
    public func checkRename(of entry: CollectionEntry, to name: CollectionName) throws {
        try checkFree(name.canonicalText, inFolder: entry.folderID, for: entry)
    }

    /// Checks that a folder or collection of this tree can go into this folder, or to the top
    /// level for nil.
    ///
    /// - Throws: `CatalogError.collectionFolderInsideItself`, `collectionNameTaken` or
    ///   `collectionFolderNotFound`.
    public func checkMove(of entry: CollectionEntry, toFolder folderID: Int64?) throws {
        try checkPlace(of: entry, inFolder: folderID)
        if let name = comparedNames[entry] { try checkFree(name, inFolder: folderID, for: entry) }
    }

    /// Checks that a folder or collection of this tree can have this name and this place at once. It
    /// may be the name or the place that it has.
    ///
    /// - Throws: What `checkMove(of:toFolder:)` does. Only the new name counts.
    public func checkChange(of entry: CollectionEntry, to name: CollectionName, inFolder folderID: Int64?) throws {
        try checkPlace(of: entry, inFolder: folderID)
        try checkFree(name.canonicalText, inFolder: folderID, for: entry)
    }

    private func checkPlace(of entry: CollectionEntry, inFolder folderID: Int64?) throws {
        guard let folderID else { return }
        _ = try folder(id: folderID)
        if case .folder(let moved) = entry, try branch(of: moved.id).contains(folderID) {
            throw CatalogError.collectionFolderInsideItself(moved.id)
        }
    }

    /// The name for a copy of a smart collection, in the same folder: "Italy copy", or the first free
    /// one with a number, such as "Italy copy 2". A copy of a copy is named after the original
    /// too: "Italy copy 2" beside "Italy copy" gives "Italy copy 3", but alone "Italy copy".
    ///
    /// - Throws: `CatalogError.unreadableSmartCollection` if its name can't be read.
    public func nameOfCopy(of collection: CollectionReference) throws -> CollectionName {
        guard let name = collection.name?.text else {
            throw CatalogError.unreadableSmartCollection(collection)
        }
        let original = name.replacing(/\ copy( [0-9]+)?$/, with: "")
        return try CollectionName("\(original) copy").firstFree { copy in
            do {
                try checkNew(copy, inFolder: collection.folderID)
                return false
            } catch CatalogError.collectionNameTaken {
                return true
            }
        }
    }

    /// The one rule about names: everything directly in one folder has different ones, folders
    /// and collections together. The same goes for the top level.
    private func checkFree(_ comparedName: String, inFolder folderID: Int64?, for changed: CollectionEntry?) throws {
        let entries = folders.lazy.map(CollectionEntry.folder) + collections.lazy.map(CollectionEntry.collection)
        let other = entries.first {
            $0.folderID == folderID && comparedNames[$0] == comparedName && $0 != changed
        }
        if let other { throw CatalogError.collectionNameTaken(by: other) }
    }

    // MARK: Deleting a folder

    /// What deleting a folder deletes, for asking the user first.
    ///
    /// - Throws: `CatalogError.collectionFolderNotFound`.
    public func contents(of folderID: Int64) throws -> CollectionFolderContents {
        let folderIDs = try branch(of: folderID)
        return CollectionFolderContents(folderIDs: Set(folderIDs), collectionIDs: collectionIDs(in: folderIDs))
    }

    /// What has to be deleted with a folder, first the collections and then the folders. Each
    /// comes before what it needs: a collection before those that it uses, and a folder before
    /// the one it is in.
    ///
    /// - Parameters:
    ///   - contents: What the user agreed to.
    ///   - uses: Those of all collections.
    /// - Throws: `CatalogError.smartCollectionInUse` with the collections outside that use one
    ///   inside, `collectionFolderChanged` if anything else would go by now, and
    ///   `collectionFolderNotFound`.
    public func deletionOrder(
        of folderID: Int64, expecting contents: CollectionFolderContents, uses: CollectionUses
    ) throws -> (collectionIDs: [Int64], folderIDs: [Int64]) {
        let folderIDs = try branch(of: folderID)
        let collectionIDs = collectionIDs(in: folderIDs)
        // First, because agreeing to something else wouldn't help.
        let users = uses.users(of: collectionIDs)
        guard users.isEmpty else {
            throw CatalogError.smartCollectionInUse(by: collections.filter { users.contains($0.id) })
        }
        let current = CollectionFolderContents(folderIDs: Set(folderIDs), collectionIDs: collectionIDs)
        guard current == contents else { throw CatalogError.collectionFolderChanged(current) }
        // Only a damaged catalog has a loop.
        guard let usedFirst = uses.order(of: collectionIDs) else { throw CatalogError.invalidStoredData }
        return (usedFirst.reversed(), folderIDs.reversed())
    }

    /// The folder and all that are nested in it, each after the one it is in.
    private func branch(of folderID: Int64) throws -> [Int64] {
        var branch = [try folder(id: folderID).id]
        var found = Set(branch)
        // `folders` has the same order, so going through it once is enough.
        for folder in folders {
            guard let parentID = folder.parentID, found.contains(parentID) else { continue }
            found.insert(folder.id)
            branch.append(folder.id)
        }
        return branch
    }

    private func collectionIDs(in folderIDs: [Int64]) -> Set<Int64> {
        let folderIDs = Set(folderIDs)
        return Set(collections.filter { $0.folderID.map(folderIDs.contains) ?? false }.map(\.id))
    }
}
