import ChidoriDomain

/// Use cases for the smart collections in the sidebar (decision 0023). Each change says what it did.
public struct SmartCollections: Sendable {
    private let catalog: any SmartCollectionCatalog
    private let writer: any CatalogWriter

    public init(catalog: any SmartCollectionCatalog, writer: any CatalogWriter) {
        self.catalog = catalog
        self.writer = writer
    }

    /// All collection folders and smart collections, as they are inside each other.
    public func tree() throws -> CollectionTree {
        try catalog.collectionTree()
    }

    /// Which smart collections use which others.
    public func uses() throws -> CollectionUses {
        try catalog.collectionUses()
    }

    /// A smart collection with its rules, to edit them. Throws what
    /// `SmartCollectionCatalog.smartCollection(id:)` does.
    public func collection(_ id: Int64) throws -> SmartCollection {
        try catalog.smartCollection(id: id)
    }

    /// How the items of a smart collection differ from those that are shown of it. Interrupts the
    /// search if the task is canceled.
    ///
    /// Throws what `SmartCollectionCatalog.itemIDs(inSmartCollection:)` does.
    ///
    /// `@concurrent` keeps comparing millions of IDs off the main thread.
    @concurrent
    public func changes(in id: Int64, since shown: [Int64]) async throws -> FitChanges {
        FitChanges(from: shown, to: try await catalog.itemIDs(inSmartCollection: id))
    }

    /// How many items a smart collection would have with these rules. Interrupts the search if the
    /// task is canceled.
    ///
    /// Throws what `SmartCollectionCatalog.matchCount(of:editing:)` does.
    ///
    /// `@concurrent` keeps it off the main thread.
    @concurrent
    public func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        try await catalog.matchCount(of: rules, editing: id)
    }

    /// Saves a new smart collection in a collection folder, or at the top level for nil.
    ///
    /// Throws `CatalogError.keywordNotFound` or `folderNotFound` if its rules name something that
    /// is gone, `collectionNameTaken`, and `collectionFolderNotFound`.
    public func save(
        _ rules: RuleTree, as name: CollectionName, inFolder folderID: Int64? = nil
    ) throws -> CollectionChange {
        try writer.createSmartCollection(named: name, rules: rules, inFolder: folderID)
    }

    /// Makes an empty collection folder in another one, or at the top level for nil. Throws
    /// `CatalogError.collectionNameTaken` and `collectionFolderNotFound`.
    public func createFolder(named name: CollectionName, inFolder parentID: Int64?) throws -> CollectionChange {
        try writer.createCollectionFolder(named: name, inFolder: parentID)
    }

    /// Gives a smart collection or a collection folder another name. Another spelling of its own is
    /// fine. Throws `CatalogError.collectionNameTaken`, and `smartCollectionNotFound` or
    /// `collectionFolderNotFound` if it is gone.
    public func rename(_ entry: CollectionEntry, to name: CollectionName) throws -> CollectionChange {
        switch entry {
        case .folder(let folder): try writer.renameCollectionFolder(folder.id, to: name)
        case .collection(let collection): try writer.renameSmartCollection(collection.id, to: name)
        }
    }

    /// Puts a smart collection, or a collection folder with everything in it, into a collection folder,
    /// or at the top level for nil. Throws what `CollectionTree.checkMove(of:toFolder:)` does, and
    /// `smartCollectionNotFound` if it is gone.
    public func move(_ entry: CollectionEntry, toFolder folderID: Int64?) throws -> CollectionChange {
        switch entry {
        case .folder(let folder): try writer.moveCollectionFolder(folder.id, toFolder: folderID)
        case .collection(let collection): try writer.moveSmartCollection(collection.id, toFolder: folderID)
        }
    }

    /// Deletes a collection folder and everything in it, but no photo. Throws what
    /// `CatalogWriter.deleteCollectionFolder(_:expecting:)` does.
    ///
    /// - Parameter contents: What the user agreed to.
    public func deleteFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws -> CollectionChange {
        try writer.deleteCollectionFolder(id, expecting: contents)
    }

    /// Saves another name, another place and other rules for a smart collection, or none of them.
    ///
    /// Throws what `save` does, `smartCollectionNotFound`, and `smartCollectionLoop` if it would
    /// use itself.
    ///
    /// - Parameter destination: Nil if it stays where it is by then.
    public func change(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> CollectionChange {
        try writer.changeSmartCollection(id, to: name, movingTo: destination, rules: rules)
    }

    /// Saves another smart collection with the same rules in the same folder, named as
    /// `CollectionTree.nameOfCopy(of:)` says.
    ///
    /// Throws what `collection(_:)` and `save(_:as:inFolder:)` do. So one whose rules name something
    /// that is gone can't be duplicated.
    public func duplicate(_ id: Int64) throws -> CollectionChange {
        let original = try catalog.smartCollection(id: id)
        let name = try catalog.collectionTree().nameOfCopy(of: original.reference)
        return try save(original.rules, as: name, inFolder: original.folderID)
    }

    /// Deletes a smart collection, but none of its photos. Throws
    /// `CatalogError.smartCollectionInUse` while the rules of others name it.
    public func delete(_ id: Int64) throws -> CollectionChange {
        try writer.deleteSmartCollection(id)
    }
}
