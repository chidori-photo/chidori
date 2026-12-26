import ChidoriServices

/// What is in the place of the catalog's file.
public enum CatalogFileState: Equatable, Sendable {
    case missing(hasLog: Bool)
    case empty
    case catalog
}

extension CatalogDatabase {
    public static func stateOfFile(atPath path: String) throws -> CatalogFileState { .missing(hasLog: false) }
    public static func startAnew(atPath path: String, clock: any CatalogClock = SystemCatalogClock()) throws {}
}
