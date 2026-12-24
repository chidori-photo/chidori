import ChidoriDomain

/// Reads smart collections from the catalog. `CatalogWriter` changes them.
public protocol SmartCollectionCatalog: Sendable {
    /// All smart collections, in the order in which they were created.
    ///
    /// Without their rules, so that one with rules that can't be read doesn't hide the
    /// others, and can still be renamed, changed or deleted. One with a name that can't be
    /// read is in the list too, without a name.
    func smartCollections() throws -> [CollectionReference]
    /// One smart collection with its rules. Keywords and folders that these name may be
    /// gone by now.
    ///
    /// - Throws: `CatalogError.smartCollectionNotFound`; `unreadableSmartCollection` if this
    ///   version can't read its name or rules; `invalidStoredData` if the catalog has other
    ///   uses for it than its rules name, so that it could be part of a loop; and
    ///   `storageFailure`.
    func smartCollection(id: Int64) throws -> SmartCollection
}
