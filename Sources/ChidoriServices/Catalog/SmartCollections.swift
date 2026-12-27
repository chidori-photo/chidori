import ChidoriDomain

/// Use cases for the smart collections in the sidebar (decision 0023).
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
    public func changes(in id: Int64, since shown: [Int64]) async throws -> CollectionChanges {
        CollectionChanges(from: shown, to: try await catalog.itemIDs(inSmartCollection: id))
    }

    /// Saves a new smart collection at the top level.
    ///
    /// Throws `CatalogError.keywordNotFound` or `folderNotFound` if its rules name something that
    /// is gone, and `collectionNameTaken`.
    public func save(_ rules: RuleTree, as name: CollectionName) throws -> SmartCollection {
        try writer.createSmartCollection(named: name, rules: rules)
    }

    /// Saves another name and other rules for a smart collection, or neither of them.
    ///
    /// Throws what `save` does, `smartCollectionNotFound`, and `smartCollectionLoop` if it would
    /// use itself.
    public func change(_ id: Int64, to name: CollectionName, rules: RuleTree) throws -> SmartCollection {
        try writer.changeSmartCollection(id, to: name, rules: rules)
    }

    /// Deletes a smart collection, but none of its photos. Throws
    /// `CatalogError.smartCollectionInUse` while the rules of others name it.
    public func delete(_ id: Int64) throws {
        try writer.deleteSmartCollection(id)
    }
}
