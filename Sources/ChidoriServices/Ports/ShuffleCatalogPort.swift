import ChidoriDomain

/// Read port for ordering sessions: what the catalog knows about a whole
/// population, as plain numbers instead of a `MediaItem` for each of millions of
/// items.
///
/// Each call reads the catalog at one moment, also while photos are being
/// indexed. All IDs are positive; any other is `CatalogError.invalidStoredData`,
/// because nothing checks millions of them again. An unknown folder throws `CatalogError.folderNotFound`.
///
/// `checkCancellation` is called every few thousand items. If it throws, the
/// read stops and passes the error on. From a task, pass `Task.checkCancellation`.
public protocol ShuffleCatalog: Sendable {
    /// Reads a population with the groups that `configuration` balances, sorted
    /// and checked for the shuffle. Items count as missing if they or the folder
    /// they are in are missing.
    ///
    /// - Throws: `ShuffleError.folderCycle` if the shuffle needs the folder tree
    ///   and the open folder is inside itself.
    func shuffleInput(
        of population: Population,
        for configuration: ShuffleConfiguration,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationInput

    /// Reads the IDs of a population, missing items included: all of them, or
    /// only those above `itemID`, which is much faster.
    func itemIDs(
        of population: Population,
        newerThan itemID: Int64?,
        checkCancellation: @escaping () throws -> Void
    ) throws -> PopulationItemIDs

    /// Reads the IDs of a population, missing items included, in the order of
    /// `FolderSort`.
    ///
    /// The catalog sorts them itself, and has no first item before it has sorted
    /// all. A check between two items would come too late, so this stops when its
    /// task is canceled, wherever the read is, and throws `CancellationError`.
    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs

    /// The seed a folder got when it was reshuffled, or nil if it never was.
    func shuffleSeed(ofFolder folderID: Int64) throws -> ShuffleSeed?
}
