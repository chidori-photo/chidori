import ChidoriDomain

/// Use cases for the names that the user gives the color labels (decision 0027).
public struct ColorLabelNames: Sendable {
    private let catalog: any LabelNameCatalog
    private let writer: any CatalogWriter

    public init(catalog: any LabelNameCatalog, writer: any CatalogWriter) {
        self.catalog = catalog
        self.writer = writer
    }

    public func all() throws -> LabelNames {
        try catalog.labelNames()
    }

    /// Saves what the user typed as the name of a label, and returns all names. Nothing visible
    /// takes the name away.
    ///
    /// Throws `CatalogError.labelNameTooLong`, `labelNameTaken` and `labelNameMeansNone`.
    public func call(_ label: Label, _ typed: String) throws -> LabelNames {
        try writer.setLabelName(LabelName(typed), for: label)
    }
}
