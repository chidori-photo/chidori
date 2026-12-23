import ChidoriDomain

/// Reads keywords from the catalog. `CatalogWriter` changes them.
public protocol KeywordCatalog: Sendable {
    /// All keywords, for the tree and for autocomplete. The catalog isn't asked again
    /// while the user types.
    func keywordTree() throws -> KeywordTree
    /// How many of the given items have each keyword, by keyword ID. Keywords that
    /// none of them has are left out, and so are those that are only implied.
    func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> [Int64: Int]
}
