// Covers the order and the empty filter in features/browsing/filter.feature.
import Testing
import ChidoriDomain
import ChidoriServices

/// Answers with a function instead of a catalog.
private struct StubCatalog: FilterCatalog {
    let answer: @Sendable () throws -> Set<Int64>

    func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        try answer()
    }
}

private struct WasAsked: Error {}

@Test func anEmptyFilterShowsEverythingWithoutAskingTheCatalog() async throws {
    let snapshot = try MediaIDSnapshot(folderID: 1, itemIDs: [3, 1, 2])
    let filterItems = FilterMediaItems(catalog: StubCatalog { throw WasAsked() })
    #expect(try await filterItems.execute(MediaFilter(), in: snapshot) == snapshot)
    for filter in [MediaFilter(keywordIDs: [1]), MediaFilter(labels: [nil])] {
        await #expect(throws: WasAsked.self) { _ = try await filterItems.execute(filter, in: snapshot) }
    }
}

@Test func aShuffledOrderStaysAndComesBack() async throws {
    let library = try ShuffledLibrary()
    let labeled = try library.add(20, to: library.trip).prefix(8) + library.add(20, to: library.day).prefix(8)
    _ = try library.catalog.setMediaItemColorLabels(ids: Array(labeled), label: .red)
    let filterItems = FilterMediaItems(catalog: library.catalog)
    let red = MediaFilter(labels: [.red])

    let all = try await library.sessions.start(library.whole, configuration: .stratified(by: .folder)).session.snapshot
    let filtered = try await filterItems.execute(red, in: all)
    #expect(filtered.population == library.whole)
    #expect(filtered.itemIDs == all.itemIDs.filter(labeled.contains))
    #expect(filtered.count == 16)
    #expect(try await filterItems.execute(MediaFilter(), in: all) == all)

    // A new photo follows at the end, with and without the filter.
    let new = try library.add(1, to: library.day)
    _ = try library.catalog.setMediaItemColorLabels(ids: new, label: .red)
    // The view doesn't show it yet.
    #expect(try await filterItems.execute(red, in: all) == filtered)
    let refreshed = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole)).session.snapshot
    #expect(try await filterItems.execute(red, in: refreshed).itemIDs == filtered.itemIDs + new)

    let nothing = try await filterItems.execute(MediaFilter(labels: [.blue]), in: refreshed)
    #expect(nothing.isEmpty)
    #expect(nothing.population == library.whole)
}

/// Otherwise a slow old result could replace that of a newer filter, or its error
/// could be shown.
@Test(arguments: [true, false])
func aCanceledFilterHasNoResult(isAnswered: Bool) async throws {
    let filterItems = FilterMediaItems(catalog: StubCatalog {
        // Canceled while the catalog is reading, so that no timing is involved.
        withUnsafeCurrentTask { $0?.cancel() }
        guard isAnswered else { throw CatalogError.storageFailure }
        return [1]
    })
    let snapshot = try MediaIDSnapshot(folderID: 1, itemIDs: [1])
    let task = Task { try await filterItems.execute(MediaFilter(labels: [.red]), in: snapshot) }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
}

/// Scenarios: features/browsing/filtered-photos-stay.feature
@Test func aFilterSaysHowManyPhotosNoLongerFit() async throws {
    let filterItems = FilterMediaItems(catalog: StubCatalog { [2, 3, 5, 99] })
    let all = try MediaIDSnapshot(folderID: 1, itemIDs: [1, 2, 3, 4, 5])
    let red = MediaFilter(labels: [.red])
    let changes = try await filterItems.changes(red, in: all, since: all.keeping([1, 3, 4]))
    #expect(changes == CollectionChanges(leavingCount: 2, arrivingCount: 2))
    #expect(try await filterItems.changes(red, in: all, since: all.keeping([2, 3, 5])).isEmpty)
    let failing = FilterMediaItems(catalog: StubCatalog { throw CatalogError.storageFailure })
    await #expect(throws: CatalogError.storageFailure) { _ = try await failing.changes(red, in: all, since: all) }
}
