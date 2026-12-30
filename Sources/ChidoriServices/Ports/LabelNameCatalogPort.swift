import ChidoriDomain

/// Reads the user's names for the color labels. `CatalogWriter` changes them.
public protocol LabelNameCatalog: Sendable {
    /// - Throws: `CatalogError.storageFailure`, or `damaged`.
    func labelNames() throws -> LabelNames
}
