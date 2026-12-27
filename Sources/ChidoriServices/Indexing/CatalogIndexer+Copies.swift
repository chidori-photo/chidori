import ChidoriDomain

/// The search for photos that can be copies of others, so that these are read before the rest.
extension CatalogIndexer {
    /// How many items to look at in one step.
    static let sharedSizesStepSize = 5_000
}
