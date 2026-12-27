import ChidoriDomain

/// Use case: hide the items of the open view that don't match a filter.
///
/// Keep the snapshot with all items, and always pass that one. Clearing the filter
/// then brings the same order back. Ask again whenever the filter or that snapshot
/// changes. After keywords or labels were changed or undone, `changes(_:in:since:)` tells
/// whether the answer is another one by now. Nothing else depends on the filter: neither the order nor the details and thumbnails already loaded.
public struct FilterMediaItems: Sendable {
    private let catalog: any FilterCatalog

    public init(catalog: any FilterCatalog) {
        self.catalog = catalog
    }

    /// Returns the matching items of `snapshot` in the same order. An empty filter
    /// returns `snapshot` without asking the catalog.
    ///
    /// Items that came into the folder after the snapshot was read aren't added.
    ///
    /// - Throws: `CancellationError` if the task was canceled, also if the result was
    ///   already there. So cancel the task of the previous filter, and an old result
    ///   never replaces a newer one. Otherwise a `CatalogError`.
    @concurrent
    public func execute(_ filter: MediaFilter, in snapshot: MediaIDSnapshot) async throws -> MediaIDSnapshot {
        guard !filter.isEmpty else { return snapshot }
        do {
            let result = snapshot.keeping(
                try await catalog.itemIDs(matching: filter, in: snapshot.population))
            try Task.checkCancellation()
            return result
        } catch {
            // Nobody needs to know why a filter failed that no longer counts.
            throw Task.isCancelled ? CancellationError() : error
        }
    }

    /// How the items in view differ from those of `all` that match the filter now.
    ///
    /// - Throws: As `execute(_:in:)`.
    @concurrent
    public func changes(
        _ filter: MediaFilter, in all: MediaIDSnapshot, since shown: MediaIDSnapshot
    ) async throws -> CollectionChanges {
        CollectionChanges(from: shown.itemIDs, to: try await execute(filter, in: all).itemIDs)
    }
}
