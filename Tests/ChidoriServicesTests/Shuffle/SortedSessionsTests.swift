// Covers open views with subfolders in features/browsing/sort-order.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The real catalog, but sorting takes as long as the test says, on a clock that
/// only the test moves.
private final class TimedCatalog: ShuffleCatalog, @unchecked Sendable {
    private let base: CatalogDatabase
    private let lock = NSLock()
    private var time = ContinuousClock.now
    private var sorts = 0
    private let sortDuration: Duration

    init(base: CatalogDatabase, sortDuration: Duration) {
        self.base = base
        self.sortDuration = sortDuration
    }

    var now: ContinuousClock.Instant { lock.withLock { time } }
    /// How often a population was sorted so far.
    var sortCount: Int { lock.withLock { sorts } }
    func pass(_ duration: Duration) { lock.withLock { time += duration } }

    func sortedItemIDs(
        of population: Population, by order: StoredSortOrder
    ) async throws -> PopulationItemIDs {
        let read = try await base.sortedItemIDs(of: population, by: order)
        lock.withLock { sorts += 1 }
        pass(sortDuration)
        return read
    }

    func shuffleInput(
        of population: Population, for configuration: ShuffleConfiguration,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationInput {
        try await base.shuffleInput(of: population, for: configuration, checkCancellation: checkCancellation)
    }

    func itemIDs(
        of population: Population, newerThan itemID: Int64?,
        checkCancellation: @escaping @Sendable () throws -> Void
    ) async throws -> PopulationItemIDs {
        try await base.itemIDs(of: population, newerThan: itemID, checkCancellation: checkCancellation)
    }
}

/// Sessions whose sorting takes two seconds on the clock of `timed`.
private func makeTimedSessions(
    _ library: ShuffledLibrary
) -> (timed: TimedCatalog, sessions: OrderingSessions) {
    let timed = TimedCatalog(base: library.catalog, sortDuration: .seconds(2))
    let sessions = OrderingSessions(
        catalog: timed, seed: ShuffleSeed(rawValue: 1),
        makeSeed: { ShuffleSeed(rawValue: 1) },
        now: { timed.now })
    return (timed, sessions)
}

/// Fills Trip and Day with photos that have the same names and mixed dates.
private func fill(_ library: ShuffledLibrary) throws {
    for (number, name) in ["b.jpg", "a.jpg", "c.jpg", "d.jpg"].enumerated() {
        try library.put(
            name, in: library.trip, captureDate: Int64(100 * number),
            modifiedAt: Int64(800 - 100 * number), dateAdded: Int64(10 - number))
        try library.put(
            name, in: library.day, captureDate: number == 3 ? nil : Int64(100 * number + 50),
            modifiedAt: Int64(850 - 100 * number), dateAdded: Int64(number))
    }
}

@Test(arguments: StoredSortOrder.allCases)
func aSortedSessionMixesThePhotosOfAllFolders(order: StoredSortOrder) async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    try library.add(2, to: library.other)

    for (population, count) in [(library.own, 4), (library.whole, 8)] {
        let update = try await library.sessions.start(population, sortedBy: order)
        #expect(update.itemIDs.count == count)
        #expect(update.itemIDs == (try library.sorted(population, by: order)))
        #expect(update.session.population == population)
        #expect(update.session.order == .sorted(order))
        #expect(update.session.seed == nil)
        #expect(update.session.configuration == nil)
    }
}

@Test(arguments: [true, false])
func aRefreshThatFindsNothingKeepsTheRevision(includesSubfolders: Bool) async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let population = Population(folderID: library.trip.id, includesSubfolders: includesSubfolders)
    let shown = try await library.sessions.start(population, sortedBy: .captureDate)

    for reason in [OrderingRefresh.whileIndexing, .afterChanges, .indexingEnded] {
        // Not a photo of this view.
        try library.add(1, to: library.other)
        let update = try #require(try await library.sessions.refresh(reason, of: population))
        #expect(update.revision == shown.revision)
        #expect(update.itemIDs == shown.itemIDs)
    }
}

@Test(arguments: [OrderingRefresh.afterChanges, .indexingEnded])
func aPhotoMovesWhenItsCaptureDateChanges(reason: OrderingRefresh) async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let shown = try await library.sessions.start(library.whole, sortedBy: .captureDate)
    let last = try #require(shown.itemIDs.last)
    // Photo d in Day had no date.
    #expect(try library.put("d.jpg", in: library.day, captureDate: 9_000) == last)

    let update = try #require(try await library.sessions.refresh(reason, of: library.whole))

    #expect(update.itemIDs == [last] + shown.itemIDs.dropLast())
    #expect(update.revision == shown.revision + 1)
}

@Test(arguments: [OrderingRefresh.afterChanges, .indexingEnded])
func aPhotoMovesWhenItsModificationDateChanges(reason: OrderingRefresh) async throws {
    let library = try ShuffledLibrary()
    let first = try library.put("a.jpg", in: library.trip, modifiedAt: 1_000)
    let second = try library.put("b.jpg", in: library.trip, modifiedAt: 2_000)
    let inDay = try library.put("c.jpg", in: library.day, modifiedAt: 3_000)
    let moved = try library.put("d.jpg", in: library.day, modifiedAt: 1_500)
    let shown = try await library.sessions.start(library.whole, sortedBy: .dateModified)
    #expect(shown.itemIDs == [inDay, second, moved, first])

    // Its file changed, so it moves to the top of the whole order, across subfolders.
    #expect(try library.put("d.jpg", in: library.day, modifiedAt: 9_000) == moved)
    let update = try #require(try await library.sessions.refresh(reason, of: library.whole))

    #expect(update.itemIDs == [moved, inDay, second, first])
    #expect(update.revision == shown.revision + 1)
}

@Test(arguments: [OrderingRefresh.afterChanges, .indexingEnded])
func aPhotoThatMovesInWithAnOlderIDAppearsInItsPlace(reason: OrderingRefresh) async throws {
    let library = try ShuffledLibrary()
    // Older than all others.
    let older = try library.add(2, to: library.other)
    try fill(library)
    let gone = try library.put("z.jpg", in: library.trip)
    let shown = try await library.sessions.start(library.whole, sortedBy: .filename)
    try library.move(older[0], to: library.day)
    try library.move(gone, to: library.other)

    // It has no new ID, so a poll doesn't notice it.
    let during = try await library.sessions.refresh(.whileIndexing, of: library.whole)
    #expect(during?.revision == shown.revision)

    let update = try #require(try await library.sessions.refresh(reason, of: library.whole))
    #expect(update.itemIDs == (try library.sorted(library.whole, by: .filename)))
    #expect(update.itemIDs.contains(older[0]))
    #expect(!update.itemIDs.contains(gone))
    #expect(update.revision == shown.revision + 1)
}

@Test func aMissingPhotoStaysInItsPlace() async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let shown = try await library.sessions.start(library.whole, sortedBy: .dateAdded)
    try library.catalog.markMediaItemsMissing(ids: [shown.itemIDs[2]])

    #expect(try await library.sessions.refresh(.afterChanges, of: library.whole)?.revision == shown.revision)
    #expect(try await library.sessions.start(library.whole, sortedBy: .dateAdded).itemIDs == shown.itemIDs)
}

@Test func whileIndexingAnOrderIsOnlySortedAgainAfterAPause() async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let (timed, sessions) = makeTimedSessions(library)
    let shown = try await sessions.start(library.whole, sortedBy: .filename)

    // Nothing is new, so nothing is sorted, however much time has passed.
    timed.pass(.seconds(100))
    let unchanged = try #require(try await sessions.refresh(.whileIndexing, of: library.whole))
    #expect(unchanged.revision == shown.revision)
    #expect(timed.sortCount == 1)
    #expect(shown.hasReadAll && !unchanged.hasReadAll, "photos can be gone that are still in it")

    // The first sort is long ago.
    try library.put("e.jpg", in: library.day)
    let second = try #require(try await sessions.refresh(.whileIndexing, of: library.whole))
    #expect(timed.sortCount == 2)
    #expect(second.revision == shown.revision + 1)
    #expect(second.itemIDs == (try library.sorted(library.whole, by: .filename)))
    #expect(second.hasReadAll)

    // It took 2 seconds, so the next one waits for 20.
    try library.put("0.jpg", in: library.trip)
    for pause in [Duration.zero, .milliseconds(19_999)] {
        timed.pass(pause)
        let skipped = try #require(try await sessions.refresh(.whileIndexing, of: library.whole))
        #expect(skipped.revision == second.revision)
        #expect(skipped.itemIDs == second.itemIDs)
        #expect(!skipped.hasReadAll)
    }
    #expect(timed.sortCount == 2)

    // Polls that were skipped found the photo before. It isn't lost.
    timed.pass(.milliseconds(1))
    let third = try #require(try await sessions.refresh(.whileIndexing, of: library.whole))
    #expect(timed.sortCount == 3)
    #expect(third.revision == second.revision + 1)
    #expect(third.itemIDs == (try library.sorted(library.whole, by: .filename)))
}

@Test(arguments: [OrderingRefresh.afterChanges, .indexingEnded])
func whatWasSkippedIsFoundByTheNextCompleteRefresh(reason: OrderingRefresh) async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let (timed, sessions) = makeTimedSessions(library)
    let shown = try await sessions.start(library.whole, sortedBy: .captureDate)
    try library.put("new.jpg", in: library.day, captureDate: 120)
    #expect(try await sessions.refresh(.whileIndexing, of: library.whole)?.revision == shown.revision)

    // No time has passed since. The end of indexing doesn't wait.
    let update = try #require(try await sessions.refresh(reason, of: library.whole))
    #expect(update.itemIDs == (try library.sorted(library.whole, by: .captureDate)))
    #expect(update.itemIDs.count == shown.itemIDs.count + 1)
    #expect(update.revision == shown.revision + 1)

    // That was a sort too, so the next pause begins with it.
    try library.put("newer.jpg", in: library.day)
    timed.pass(.seconds(19))
    #expect(try await sessions.refresh(.whileIndexing, of: library.whole)?.revision == update.revision)
    #expect(timed.sortCount == 2)
}

@Test func aSortedOrderThatFailsLeavesTheOneShown() async throws {
    let library = try ShuffledLibrary()
    try fill(library)
    let shown = try await library.sessions.start(library.whole, sortedBy: .filename)

    await #expect(throws: CatalogError.folderNotFound(99)) {
        _ = try await library.sessions.start(
            Population(folderID: 99, includesSubfolders: true), sortedBy: .filename)
    }

    let update = try #require(try await library.sessions.refresh(.afterChanges, of: library.whole))
    #expect(update.revision == shown.revision)
    #expect(update.itemIDs == shown.itemIDs)
}
