/// Typed errors returned by catalog use cases and ports.
///
/// The domain and services expose these codes instead of GRDB or SQLite
/// errors or user-facing sentences; the presentation layer decides the copy.
public enum CatalogError: Error, Equatable, Sendable {
    /// The catalog already has its single root folder (decision 0003 / D2).
    case rootFolderAlreadyExists
    /// The catalog has no root folder yet.
    case rootFolderNotFound
    /// No folder with this catalog ID exists.
    case folderNotFound(Int64)
    /// An index scope selection is empty or contains invalid IDs.
    case invalidIndexScope
    /// A caller supplied a malformed index-scope plan.
    case invalidIndexScopePlan
    /// A folder index-state change violates the legal transition table (D19).
    case invalidIndexTransition(from: IndexState, to: IndexState)
    /// A planned folder change no longer matches the stored folder state.
    case indexStateConflict(folderID: Int64, expected: IndexState, actual: IndexState)
    /// The persistence adapter failed to read or write the catalog.
    case storageFailure
    /// A stored row violates the domain's canonical encoding or value rules.
    case invalidStoredData
}
