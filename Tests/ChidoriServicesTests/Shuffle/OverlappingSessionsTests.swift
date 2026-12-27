// Covers "Only my latest choice counts" in features/browsing/shuffle.feature, and
// the same for sorted orders in features/browsing/sort-order.feature.
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Each test decides when a read of the catalog ends. A waiting read blocks one
/// of Swift's shared threads, so these tests run one after another.
@Suite(.serialized)
struct OverlappingSessionsTests {
    private let library: ShuffledLibrary
    private var sessions: OrderingSessions { library.sessions }
    private var gate: StalledReads { library.gated.gate }
    private let byFolder = ShuffleConfiguration.stratified(by: .folder)

    /// Swift Testing makes a new instance for every test.
    init() throws {
        library = try ShuffledLibrary(isGated: true)
        try library.add(20, to: library.trip)
        try library.add(5, to: library.other)
    }

    private func start(
        _ population: Population? = nil, _ configuration: ShuffleConfiguration = .uniform,
        seed: SeedChoice = .kept
    ) -> Task<OrderingUpdate, any Error> {
        let population = population ?? library.own
        return Task { try await sessions.start(population, configuration: configuration, seed: seed) }
    }

    private func startSorted(by order: StoredSortOrder = .filename) -> Task<OrderingUpdate, any Error> {
        Task { try await sessions.start(library.own, sortedBy: order) }
    }

    private func refresh(_ reason: OrderingRefresh) -> Task<OrderingUpdate?, any Error> {
        Task { try await sessions.refresh(reason, of: library.own) }
    }

    /// Starts a first session, whose read is number 1.
    private func startFirst() async throws -> OrderingUpdate {
        let first = start()
        try await gate.waitForRead(1)
        gate.release(1)
        return try await first.value
    }

    /// 500 until a reshuffle is complete.
    private var savedSeed: UInt64 { library.savedSeed.rawValue }

    private func expectCanceled(_ task: Task<OrderingUpdate, any Error>) async {
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func reshufflingReplacesAFirstOrderThatIsStillWorkedOut() async throws {
        let first = start()
        try await gate.waitForRead(1)
        let reshuffled = start(seed: .new)
        try await library.waitForRequest(2)
        // The new order waits until the old one has stopped, so that memory for
        // millions of photos is needed only once.
        #expect(gate.startedCount == 1)

        gate.release(1)
        await expectCanceled(first)
        try await gate.waitForRead(2)
        gate.release(2)

        let update = try await reshuffled.value
        #expect(update.session.seed?.rawValue == 1_000)
        #expect(update.revision == 1)
        #expect(savedSeed == 1_000)
        gate.open()
        #expect(try await sessions.refresh(.afterChanges, of: library.own)?.itemIDs == update.itemIDs)
    }

    @Test func theLastOfSeveralReshufflesCounts() async throws {
        let tasks = [start(seed: .given(ShuffleSeed(rawValue: 1)))]
        try await gate.waitForRead(1)
        let second = start(seed: .given(ShuffleSeed(rawValue: 2)))
        try await library.waitForRequest(2)
        let third = start(seed: .given(ShuffleSeed(rawValue: 3)))
        try await library.waitForRequest(3)
        gate.open()

        await expectCanceled(tasks[0])
        await expectCanceled(second)
        #expect(try await third.value.session.seed?.rawValue == 3)
        #expect(savedSeed == 3)
        // The second one had nothing left to do, so it never read the catalog.
        #expect(gate.startedCount == 2)
    }

    @Test func aRefreshWaitsForTheFirstOrder() async throws {
        let first = start()
        try await gate.waitForRead(1)
        let added = try library.add(3, to: library.trip)
        let refreshed = refresh(.whileIndexing)
        try await library.waitForRequest(2)
        #expect(gate.startedCount == 1)
        gate.open()

        let before = try await first.value
        #expect(before.itemIDs.count == 20)
        let update = try #require(try await refreshed.value)
        #expect(update.itemIDs.starts(with: before.itemIDs))
        #expect(update.itemIDs.suffix(3).sorted() == added)
        #expect(update.revision == before.revision + 1)
    }

    @Test func aRefreshWaitsForAReshuffle() async throws {
        let before = try await startFirst()
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(2)
        let added = try library.add(3, to: library.trip)
        let refreshed = refresh(.whileIndexing)
        try await library.waitForRequest(3)
        gate.open()

        let order = try await reshuffled.value
        #expect(order.itemIDs != before.itemIDs)
        let update = try #require(try await refreshed.value)
        #expect(update.itemIDs.starts(with: order.itemIDs))
        #expect(update.itemIDs.suffix(3).sorted() == added)
        #expect(update.session.seed?.rawValue == 1_000)
    }

    @Test(arguments: [nil, CatalogError.storageFailure])
    func aReshuffleReplacesARefresh(lateError: CatalogError?) async throws {
        _ = try await startFirst()
        let added = try library.add(3, to: library.trip)
        let refreshed = refresh(.whileIndexing)
        try await gate.waitForRead(2)
        let reshuffled = start(seed: .new)
        try await library.waitForRequest(3)
        gate.release(2, throwing: lateError)
        try await gate.waitForRead(3)
        gate.release(3)

        // Both show the new order, which already has the added photos. The
        // refresh doesn't read the catalog again.
        let update = try await reshuffled.value
        #expect(Set(added).isSubset(of: update.itemIDs))
        #expect(!update.session.needsBalancing)
        let refresh = try #require(try await refreshed.value)
        #expect(refresh.revision == update.revision)
        #expect(refresh.itemIDs == update.itemIDs)
        #expect(gate.startedCount == 3)
    }

    @Test func aRefreshIsMadeUpForIfTheReshuffleThatReplacedItIsCanceled() async throws {
        let before = try await startFirst()
        let added = try library.add(3, to: library.trip)
        let refreshed = refresh(.indexingEnded)
        try await gate.waitForRead(2)
        let reshuffled = start(seed: .new)
        try await library.waitForRequest(3)
        gate.release(2)
        try await gate.waitForRead(3)
        await sessions.cancel()
        gate.open()

        await expectCanceled(reshuffled)
        let update = try #require(try await refreshed.value)
        #expect(Set(update.itemIDs) == Set(before.itemIDs + added))
        #expect(update.session.seed == before.session.seed)
        #expect(!update.session.needsBalancing)
        #expect(savedSeed == 500)
    }

    @Test func cancelingAReshuffleKeepsTheOrderAndSeed() async throws {
        let before = try await startFirst()
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(2)
        await sessions.cancel()
        gate.open()

        await expectCanceled(reshuffled)
        #expect(savedSeed == 500)
        let update = try #require(try await sessions.refresh(.afterChanges, of: library.own))
        #expect(update.itemIDs == before.itemIDs)
        #expect(update.revision == before.revision)
        // The seed that was given up isn't used later either.
        #expect(try await start().value.session.seed == before.session.seed)
    }

    @Test func cancelingARefreshLeavesTheSession() async throws {
        let before = try await startFirst()
        try library.add(3, to: library.trip)
        let refreshed = refresh(.whileIndexing)
        try await gate.waitForRead(2)
        refreshed.cancel()
        gate.open()

        await #expect(throws: CancellationError.self) { _ = try await refreshed.value }
        let update = try #require(try await sessions.refresh(.whileIndexing, of: library.own))
        #expect(update.itemIDs.count == before.itemIDs.count + 3)
    }

    @Test func anotherStrategyKeepsTheSeedOfAnUnfinishedReshuffle() async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        let stratified = start(library.whole, byFolder)
        try await library.waitForRequest(2)
        gate.open()

        await expectCanceled(reshuffled)
        let update = try await stratified.value
        #expect(update.session.seed?.rawValue == 1_000)
        #expect(update.session.configuration == byFolder)
        #expect(savedSeed == 1_000)
    }

    /// The seed belongs to no folder.
    @Test func anotherFolderKeepsTheSeedOfAnUnfinishedReshuffle() async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        let other = start(Population(folderID: library.other.id))
        try await library.waitForRequest(2)
        #expect(savedSeed == 500)
        gate.open()

        await expectCanceled(reshuffled)
        #expect(try await other.value.session.seed?.rawValue == 1_000)
        #expect(savedSeed == 1_000)
        // The folder that was reshuffled has the new order when it is opened again.
        #expect(try await start().value.session.seed?.rawValue == 1_000)
    }

    @Test(arguments: [true, false])
    func aReshuffleIsGivenUpIfTheNextFolderIsCanceledOrFails(isCanceled: Bool) async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        let next = start(Population(folderID: isCanceled ? library.other.id : 99))
        try await library.waitForRequest(2)
        if isCanceled { await sessions.cancel() }
        gate.open()

        await expectCanceled(reshuffled)
        await #expect(throws: (any Error).self) { _ = try await next.value }
        #expect(savedSeed == 500)
        #expect(try await start().value.session.seed?.rawValue == 500)
    }

    /// The app cancels its old task before it starts a new one. That mustn't lose
    /// the reshuffle, however far the old one got.
    @Test(arguments: [true, false])
    func cancelingTheOldTaskBeforeStartingKeepsTheNewSeed(hasStopped: Bool) async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        reshuffled.cancel()
        if hasStopped {
            gate.open()
            await expectCanceled(reshuffled)
            #expect(savedSeed == 500)
        }
        let stratified = start(library.whole, byFolder)
        try await library.waitForRequest(2)
        gate.open()

        await expectCanceled(reshuffled)
        #expect(try await stratified.value.session.seed?.rawValue == 1_000)
        #expect(savedSeed == 1_000)
    }

    /// Polls go on while photos are being indexed.
    @Test func aRefreshInBetweenKeepsTheSeedOfAnUnfinishedReshuffle() async throws {
        _ = try await startFirst()
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(2)
        reshuffled.cancel()
        gate.open()
        await expectCanceled(reshuffled)
        _ = try await refresh(.whileIndexing).value

        #expect(try await start().value.session.seed?.rawValue == 1_000)
    }

    @Test func aReshuffleCanceledBeforeItBeganStillGivesItsSeed() async throws {
        gate.open()
        let reshuffled = Task {
            // Cancels itself, so that no timing is involved.
            withUnsafeCurrentTask { $0?.cancel() }
            return try await sessions.start(library.own, configuration: .uniform, seed: .new)
        }
        await expectCanceled(reshuffled)
        #expect(try await start().value.session.seed?.rawValue == 1_000)
    }

    @Test(arguments: [true, false])
    func theSeedOfAReshuffleThatWasGivenUpIsNotTakenOver(hasStopped: Bool) async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        await sessions.cancel()
        if hasStopped {
            gate.open()
            await expectCanceled(reshuffled)
        }
        let next = start()
        try await library.waitForRequest(2)
        gate.open()

        await expectCanceled(reshuffled)
        #expect(try await next.value.session.seed?.rawValue == 500)
        #expect(savedSeed == 500)
    }

    /// The app may not have the result yet when it gives an order up. So it learns from
    /// this whether that came too late.
    @Test func givingUpTellsWhichOrderCounts() async throws {
        let first = start()
        try await gate.waitForRead(1)
        #expect(await sessions.cancel() == nil, "there was none before")
        gate.release(1)
        await expectCanceled(first)

        let second = start()
        try await gate.waitForRead(2)
        gate.release(2)
        let before = try await second.value
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(3)
        #expect(await sessions.cancel()?.revision == before.revision)
        gate.open()
        await expectCanceled(reshuffled)

        let complete = try await start(seed: .new).value
        let counting = try #require(await sessions.cancel())
        #expect(counting.revision == complete.revision)
        #expect(counting.session.order == complete.session.order)
    }

    @Test func givingUpDoesNotEndARefresh() async throws {
        let before = try await startFirst()
        try library.add(3, to: library.trip)
        let refreshed = refresh(.whileIndexing)
        try await gate.waitForRead(2)
        await sessions.cancel()
        gate.open()

        #expect(try await refreshed.value?.itemIDs.count == before.itemIDs.count + 3)
        #expect(gate.startedCount == 2)
    }

    /// It was meant for the folder that was open before.
    @Test func aRefreshThatWaitedForAnotherFolderDoesNothing() async throws {
        _ = try await startFirst()
        let other = start(Population(folderID: library.other.id))
        try await gate.waitForRead(2)
        let refreshed = refresh(.indexingEnded)
        try await library.waitForRequest(3)
        gate.open()

        let shown = try await other.value
        #expect(try await refreshed.value == nil)
        #expect(gate.startedCount == 2)
        #expect(shown.revision == 2)
    }

    /// Nothing is left to stop then, but neither the order nor its seed may count anymore.
    @Test func aReshuffleThatWasReplacedJustAfterItWasCompleteIsDropped() async throws {
        let complete = StalledReads()
        let library = try ShuffledLibrary(orderIsComplete: { try? complete.block() })
        try library.add(20, to: library.trip)
        let sessions = library.sessions
        let reshuffled = Task {
            try await sessions.start(library.own, configuration: .uniform, seed: .new)
        }
        try await complete.waitForRead(1)
        // A sorted order doesn't take over the seed, so nothing else can save it.
        let sorted = Task { try await sessions.start(library.own, sortedBy: .filename) }
        try await library.waitForRequest(2)
        complete.open()

        await expectCanceled(reshuffled)
        // The first order that was published.
        #expect(try await sorted.value.revision == 1)
        #expect(library.savedSeed.rawValue == 500)
        #expect(await sessions.seed.rawValue == 500)
    }

    /// The order and its seed count in one step. So nothing that comes later takes the
    /// seed back, even if the app hasn't shown the order yet.
    @Test(arguments: [true, false])
    func aReshuffleThatIsCompleteKeepsItsSeed(isClosed: Bool) async throws {
        gate.open()
        #expect(try await start(seed: .new).value.revision == 1)
        #expect(savedSeed == 1_000)
        if isClosed { await sessions.close() } else { await sessions.cancel() }

        #expect(try await start(Population(folderID: library.other.id))
            .value.session.seed?.rawValue == 1_000)
        #expect(savedSeed == 1_000)
    }

    @Test func closingDuringARefreshThatFindsNothingEndsTheSession() async throws {
        _ = try await startFirst()
        let refreshed = refresh(.whileIndexing)
        try await gate.waitForRead(2)
        await sessions.close()
        gate.open()

        #expect(try await refreshed.value == nil)
        #expect(try await sessions.refresh(.afterChanges, of: library.own) == nil)
    }

    @Test func closingEndsWhatIsStillWorkedOut() async throws {
        _ = try await startFirst()
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(2)
        let refreshed = refresh(.afterChanges)
        try await library.waitForRequest(3)
        await sessions.close()
        gate.open()

        await expectCanceled(reshuffled)
        #expect(try await refreshed.value == nil)
        #expect(savedSeed == 500)
        // Another view doesn't take over the seed.
        let next = try await start().value
        #expect(next.itemIDs.count == 20)
        #expect(next.session.seed?.rawValue == 500)
    }

    // MARK: Sorted orders

    @Test(arguments: [true, false])
    func theNewestOfASortedAndAShuffledOrderCounts(isSortedLast: Bool) async throws {
        let first = isSortedLast ? start() : startSorted()
        try await gate.waitForRead(1)
        let second = isSortedLast ? startSorted() : start()
        try await library.waitForRequest(2)
        // It waits until the first one has stopped.
        #expect(gate.startedCount == 1)
        gate.open()

        await expectCanceled(first)
        let update = try await second.value
        #expect(update.revision == 1)
        #expect((update.session.order == .sorted(.filename)) == isSortedLast)
        #expect((update.session.seed == nil) == isSortedLast)
        #expect(try await sessions.refresh(.afterChanges, of: library.own)?.session.order
            == update.session.order)
    }

    @Test func cancelingASortedOrderKeepsTheOneFromBefore() async throws {
        let before = try await startFirst()
        let sorted = startSorted()
        try await gate.waitForRead(2)
        await sessions.cancel()
        gate.open()

        await expectCanceled(sorted)
        let update = try #require(try await sessions.refresh(.afterChanges, of: library.own))
        #expect(update.itemIDs == before.itemIDs)
        #expect(update.session.order == before.session.order)
        #expect(update.revision == before.revision)
    }

    @Test func closingEndsAnOrderThatIsStillSorted() async throws {
        let sorted = startSorted()
        try await gate.waitForRead(1)
        let refreshed = refresh(.afterChanges)
        try await library.waitForRequest(2)
        await sessions.close()
        gate.open()

        await expectCanceled(sorted)
        #expect(try await refreshed.value == nil)
        #expect(try await sessions.refresh(.afterChanges, of: library.own) == nil)
    }

    @Test func aRefreshWaitsForASortedOrder() async throws {
        let sorted = startSorted()
        try await gate.waitForRead(1)
        // Too late for the read that is already held.
        let added = try library.put("a new one.jpg", in: library.trip)
        let refreshed = refresh(.indexingEnded)
        try await library.waitForRequest(2)
        #expect(gate.startedCount == 1)
        gate.open()

        let before = try await sorted.value
        #expect(before.itemIDs.count == 20)
        let update = try #require(try await refreshed.value)
        #expect(update.itemIDs == (try library.sorted(library.own, by: .filename)))
        #expect(update.itemIDs.contains(added))
        #expect(update.revision == before.revision + 1)
    }

    @Test func anotherOrderReplacesARefreshThatIsStillSorting() async throws {
        let first = startSorted()
        try await gate.waitForRead(1)
        gate.release(1)
        _ = try await first.value
        let refreshed = refresh(.afterChanges)
        try await gate.waitForRead(2)
        let byDate = startSorted(by: .captureDate)
        try await library.waitForRequest(3)
        gate.open()

        let update = try await byDate.value
        #expect(update.session.order == .sorted(.captureDate))
        #expect(try await refreshed.value?.revision == update.revision)
        #expect(gate.startedCount == 3)
    }

    /// The user chose something else than another random order.
    @Test func sortingGivesUpAnUnfinishedReshuffle() async throws {
        let reshuffled = start(seed: .new)
        try await gate.waitForRead(1)
        let sorted = startSorted()
        try await library.waitForRequest(2)
        gate.open()

        await expectCanceled(reshuffled)
        _ = try await sorted.value
        #expect(try await start().value.session.seed?.rawValue == 500)
        #expect(savedSeed == 500)
    }

    @MainActor
    @Test func readingNeverRunsOnTheMainThread() async throws {
        gate.open()
        _ = try await sessions.start(library.own, configuration: .uniform)
        // Enough for reading twice: to compare everything, and to balance it.
        try library.add(21, to: library.trip)
        _ = try await sessions.refresh(.indexingEnded, of: library.own)
        _ = try await sessions.start(library.own, sortedBy: .filename)
        #expect(library.gated.readsOnMainThread == [false, false, false, false])
    }
}
