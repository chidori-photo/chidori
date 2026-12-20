/// Typed errors returned by catalog use cases and ports.
///
/// The domain and services expose these codes instead of GRDB or SQLite
/// errors or user-facing sentences; the presentation layer decides the copy.
public enum CatalogError: Error, Equatable, Sendable {
    /// The catalog already has its single root folder (decision 0003 / D2).
    case rootFolderAlreadyExists
    /// The persistence adapter failed to read or write the catalog.
    case storageFailure
    /// A stored row violates the domain's canonical encoding or value rules.
    case invalidStoredData
}
