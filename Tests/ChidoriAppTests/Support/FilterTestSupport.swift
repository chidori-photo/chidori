import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Finds photos in the real catalog, or as a test says. Searches can fail or wait for a
/// gate. A search that waits has read the catalog already, so it doesn't know later changes.
final class FilterProbe: FilterCatalog, @unchecked Sendable {
    typealias Search = @Sendable (MediaFilter, Population) async throws -> Set<Int64>

    private let find: Search
    private let lock = NSLock()
    private var started: [MediaFilter] = []
    private var ended = 0
    private var gate: AppTestGate?
    private var fails = false
    private var failsOnce = false

    init(_ find: @escaping Search) { self.find = find }

    /// What was searched for so far.
    var searches: [MediaFilter] { lock.withLock { started } }
    var endedCount: Int { lock.withLock { ended } }

    func holdNextSearch(with gate: AppTestGate) { lock.withLock { self.gate = gate } }
    func setFails(_ fails: Bool) { lock.withLock { self.fails = fails } }
    func failNextSearch() { lock.withLock { failsOnce = true } }

    func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        let (gate, fails) = lock.withLock {
            defer { (self.gate, failsOnce) = (nil, false) }
            started.append(filter)
            return (self.gate, self.fails || failsOnce)
        }
        defer { lock.withLock { ended += 1 } }
        let found = try await find(filter, population)
        await gate?.wait()
        if fails {
            throw CatalogError.storageFailure
        }
        return found
    }
}

@MainActor
extension AppModel {
    /// Puts a probe between the filter and the catalog.
    func probeFilter() -> FilterProbe? {
        guard let database = environment?.catalogStore as? any FilterCatalog
                ?? (environment?.catalogStore as? BrowserReadProbe)?.base as? any FilterCatalog else {
            return nil
        }
        return probeFilter { try await database.itemIDs(matching: $0, in: $1) }
    }

    @discardableResult
    func probeFilter(_ find: @escaping FilterProbe.Search) -> FilterProbe {
        let probe = FilterProbe(find)
        environment?.filterMediaItems = FilterMediaItems(catalog: probe)
        return probe
    }

    /// Waits until the view shows what the chosen filter finds. An update says so a moment after that.
    func waitForFilter() async {
        await waitUntil {
            !self.isLookingForPhotos && self.filtering.search == nil && !self.collections.comparison.isUpdating
        }
    }

    /// Looks at once for what fits now, as after a change that the user made, and chooses Update.
    func updateFilteredPhotos(after change: FilteredChange = .labels) async {
        let comparison = collections.comparison
        comparison.wait = { _ in }
        await filterAfterChange(change)
        await waitUntil { comparison.isUpToDate }
        await updatePhotos()
    }

    /// Returns once all changes are done, and fails if they wait for the filter.
    func requireChangesToEnd() async throws {
        await waitUntil { self.runningChangeCount == 0 || !self.canChangePhotos }
        try #require(runningChangeCount == 0, "a change waits for the filter")
    }

    /// Gives everything that could go on without waiting plenty of turns.
    func leaveTurns() async {
        for _ in 0..<300 { await Task.yield() }
    }

    func filter(
        keywords: Set<Int64> = [], labels: Set<ChidoriDomain.Label?> = [], rating: RatingFilter? = nil
    ) async {
        setFilter(MediaFilter(keywordIDs: keywords, labels: labels, rating: rating))
        await waitForFilter()
    }
}
