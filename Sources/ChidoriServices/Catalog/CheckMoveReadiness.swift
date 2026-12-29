import ChidoriDomain

/// Use case: whether the user can move or rename a folder outside chidori without losing a label, a
/// rating or keywords.
public struct CheckMoveReadiness: Sendable {
    private let catalog: any MoveReadinessCatalog
    private let indexer: CatalogIndexer
    private let clock: any CatalogClock

    public init(catalog: any MoveReadinessCatalog, indexer: CatalogIndexer, clock: any CatalogClock) {
        self.catalog = catalog
        self.indexer = indexer
        self.clock = clock
    }

    /// `@concurrent` runs it off the main thread, whoever calls it.
    @concurrent
    public func execute(folderID: Int64) async throws -> MoveReadiness {
        try await catalog.moveReadiness(
            ofFolder: folderID, at: clock.nowMilliseconds(), failures: indexer.readFailures.all)
    }
}
