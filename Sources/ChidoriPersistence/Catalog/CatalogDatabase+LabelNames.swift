import ChidoriDomain
import ChidoriServices

/// The user's names for the color labels.
extension CatalogDatabase: LabelNameCatalog {
    public func labelNames() throws -> LabelNames { LabelNames() }

    public func setLabelName(_ name: LabelName?, for label: Label) throws -> LabelNames {
        throw CatalogError.storageFailure
    }
}
