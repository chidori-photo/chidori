import ChidoriDomain

/// Finds the items of the open view that match a filter.
public protocol FilterCatalog: Sendable {
    /// The IDs of all matching items of a population, missing ones included. An empty
    /// filter matches every item, and a keyword that doesn't exist none.
    ///
    /// Canceling the task stops the read, which then throws any error.
    ///
    /// - Throws: `CatalogError.folderNotFound` for an unknown folder.
    func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64>
}
