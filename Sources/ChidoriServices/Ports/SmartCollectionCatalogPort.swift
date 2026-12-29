import ChidoriDomain

/// Reads smart collections from the catalog. `CatalogWriter` changes them.
public protocol SmartCollectionCatalog: Sendable {
    /// All smart collections, in the order in which they were created.
    ///
    /// Without their rules, so that one with rules that can't be read doesn't hide the
    /// others, and can still be renamed, changed or deleted. One with a name that can't be
    /// read is in the list too, without a name.
    func smartCollections() throws -> [CollectionReference]
    /// All collection folders and smart collections, as they are inside each other. It also
    /// says what deleting a folder deletes (`CollectionTree.contents(of:)`).
    ///
    /// - Throws: `CatalogError.invalidCollectionTree` if folders contain each other, which only
    ///   a damaged catalog can have, `damaged` and `storageFailure`.
    func collectionTree() throws -> CollectionTree
    /// One smart collection with its rules. Keywords and folders that these name may be
    /// gone by now.
    ///
    /// - Throws: `CatalogError.smartCollectionNotFound`; `unreadableSmartCollection` if this
    ///   version can't read its name or rules; `invalidStoredData` if the catalog has other
    ///   uses for it than its rules name, so that it could be part of a loop; and
    ///   `damaged` or `storageFailure`.
    func smartCollection(id: Int64) throws -> SmartCollection
    /// Which smart collections use which others, so that a rule that would make a loop needn't be
    /// offered. Whether one is refused is decided when it is saved.
    func collectionUses() throws -> CollectionUses
    /// The IDs of all items in a smart collection, in no particular order. Missing items
    /// are in it like all others, as with a filter.
    ///
    /// Canceling the task stops the read, which then throws any error.
    ///
    /// - Throws: Whatever `smartCollection(id:)` throws, also for the collections that it
    ///   uses. `CatalogError.deletedTargets` names the one whose rules name something that
    ///   is gone, because no answer would be right: "not Rome" would find everything.
    ///   `smartCollectionTooLarge` for more than SQLite can do in one query, or in a short time.
    func itemIDs(inSmartCollection id: Int64) async throws -> [Int64]
    /// How many items a smart collection would have with these rules, which needn't be saved.
    ///
    /// Canceling the task stops the search, which then throws any error.
    ///
    /// - Parameter id: The smart collection whose rules are edited, or nil for a new one.
    /// - Throws: What saving them would: `CatalogError.keywordNotFound`, `folderNotFound`,
    ///   `smartCollectionNotFound` or `smartCollectionLoop`. And what `itemIDs(inSmartCollection:)`
    ///   does about the collections that they use. `smartCollectionTooLarge` then names none.
    func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount
}
