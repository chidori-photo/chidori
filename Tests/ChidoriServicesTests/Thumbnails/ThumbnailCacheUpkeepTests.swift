// Covers features/thumbnails/thumbnail-service.feature and
// features/thumbnails/thumbnail-cache-settings.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
import ChidoriPersistence
import TestSupport

/// The most thumbnails one request may delete.
private let batchSize = 64
/// Size of every thumbnail `jpeg(tag:)` makes.
private let thumbnailBytes: Int64 = 9

/// A service on the real cache index, with thumbnails already in the cache.
private struct CacheFixture {
    let clock = FakeClock(1_000_000)
    let store = TestFileStore()
    // ":memory:" is SQLite's name for a database that is never written to disk.
    let index: ObservedCacheIndex
    let service: ThumbnailService
    let cached: [ThumbnailRequest]

    /// Item 1 is the least recently used cached thumbnail.
    init(cached count: Int, budget: ThumbnailCacheBudget, accessBatchSize: Int = 32,
         generator: TestGenerator = TestGenerator()) throws {
        let database = try ThumbnailCacheDatabase(path: ":memory:")
        var cached: [ThumbnailRequest] = []
        for itemID in 0..<count {
            let item = try request(itemID: Int64(itemID + 1), path: "cached-\(itemID).jpg")
            let itemKey = try key(for: item)
            try store.writeThumbnail(jpeg(tag: 1), for: itemKey)
            try database.upsert(
                try ThumbnailCacheEntry(
                    key: itemKey,
                    itemID: item.itemID,
                    spec: .current,
                    editVersion: 0,
                    fileSize: thumbnailBytes,
                    lastAccess: Int64(itemID)
                )
            )
            cached.append(item)
        }
        self.cached = cached
        index = ObservedCacheIndex(database)
        service = ThumbnailService(
            generator: generator,
            fileStore: store,
            cacheIndex: index,
            clock: clock,
            budget: budget,
            accessBatchSize: accessBatchSize
        )
    }

    func newItem(_ number: Int) throws -> ThumbnailRequest {
        try request(itemID: Int64(100_000 + number), path: "new-\(number).jpg")
    }

    /// Requests each item in turn and counts the ones that show a thumbnail.
    func shownThumbnails(_ items: [ThumbnailRequest]) async -> Int {
        var shown = 0
        for item in items {
            clock.advance(by: 1)
            let result = await ThumbnailRequestScope.$isActive.withValue(true) {
                try? await service.requestThumbnail(for: item)
            }
            if result != nil {
                shown += 1
            }
        }
        return shown
    }

    /// Runs `action` once the cleanup that lowering the limit started is in the middle of
    /// its first batch, and returns the result as the only element.
    ///
    /// The first batch of all is removed by `updateBudget` itself.
    func duringCleanup<Result: Sendable>(
        _ action: @escaping @Sendable (isolated ThumbnailService) async -> Result
    ) -> AsyncStream<Result> {
        let (results, report) = AsyncStream<Result>.makeStream()
        store.onRemoval { [service] removals in
            guard removals == batchSize + 1 else { return }
            // This runs on the service actor. A task created there with the actor's
            // isolation joins its queue at once, so the action, which runs there too, is
            // certainly waiting before this batch ends.
            service.assumeIsolated { service in
                _ = Task(priority: .userInitiated) {
                    report.yield(await action(service))
                    report.finish()
                }
            }
        }
        return results
    }
}

extension ThumbnailService {
    /// Changes the limit several times in a row. There is no `await` in here,
    /// so no cleanup or request runs in between.
    fileprivate func updateBudgets(_ budgets: [ThumbnailCacheBudget]) throws {
        for budget in budgets {
            try updateBudget(budget)
        }
    }
}

// MARK: - Cleanup in small batches (#133)

@Test func newThumbnailsBelowTheLimitNeverReadTheIndexEntries() async throws {
    let fixture = try CacheFixture(cached: 200, budget: try budget(high: 1_000_000, low: 750_000))
    let items = try (0..<40).map { try fixture.newItem($0) }
    #expect(await fixture.shownThumbnails(items) == 40)
    #expect(fixture.index.reads.isEmpty)
    #expect(fixture.store.removals == 0)
}

@Test func scrollingPastTheLimitRemovesAtMostOneBatchPerThumbnail() async throws {
    let limit = 300 * thumbnailBytes
    let fixture = try CacheFixture(cached: 300, budget: try budget(high: limit, low: limit / 3))
    for number in 0..<100 {
        let removedBefore = fixture.store.removals
        #expect(await fixture.shownThumbnails([try fixture.newItem(number)]) == 1)
        #expect(fixture.store.removals - removedBefore <= batchSize)
        #expect(try fixture.index.totalBytes() <= limit + Int64(batchSize) * thumbnailBytes)
    }
    #expect(fixture.store.removals > 0)
    #expect(fixture.index.reads.allSatisfy { $0 <= batchSize })
    // The least recently used thumbnails went first.
    #expect(!fixture.store.contains(try key(for: fixture.cached[0])))
    #expect(fixture.store.contains(try key(for: try fixture.newItem(99))))
}

@Test func cachedThumbnailIsShownWhileALowerLimitCleansUp() async throws {
    let fixture = try CacheFixture(
        cached: 10 * batchSize,
        budget: try budget(high: 1_000_000, low: 750_000)
    )
    // The two marks are more than one batch apart, so a cleanup that stops at
    // the upper one is noticed.
    let lower = try budget(high: 200 * thumbnailBytes, low: 80 * thumbnailBytes)
    let newest = try #require(fixture.cached.last)
    let service = fixture.service
    let store = fixture.store
    let shown = fixture.duringCleanup { service in
        let result = try? await service.requestThumbnail(for: newest)
        return (cacheHit: result?.cacheHit == true, removals: store.removals)
    }

    try await service.updateBudget(lower)
    let first = try #require(await shown.first { _ in true })
    #expect(first.cacheHit)
    // Only the batch that was already running came first.
    #expect(first.removals == 2 * batchSize)

    // Cleanup goes on without further requests, down to the low-water mark.
    try await waitUntil { try fixture.index.totalBytes() <= lower.lowWaterBytes }
    #expect(fixture.index.batches.allSatisfy { $0 <= batchSize })
    #expect(try fixture.index.totalBytes() == lower.lowWaterBytes)
    #expect(store.keys().count == 80)
    #expect(store.contains(try key(for: newest)))
}

/// With two changes, the first cleanup is cancelled and ends while the second
/// one runs. It must not look as if no cleanup were running.
@Test(arguments: [1, 2])
func newThumbnailLeavesRemovalsToTheRunningCleanup(limitChanges: Int) async throws {
    let fixture = try CacheFixture(
        cached: 4 * batchSize,
        budget: try budget(high: 1_000_000, low: 750_000)
    )
    let lower = try budget(high: 20 * thumbnailBytes, low: 10 * thumbnailBytes)
    let item = try fixture.newItem(0)
    let itemKey = try key(for: item)
    let store = fixture.store
    // Put the oldest entries back before each batch until the new thumbnail is
    // saved, so the cleanup can't finish before that. The deadline only ends a
    // run that is already failing, because requests never get a turn.
    let oldest = try fixture.index.oldestEntries(limit: batchSize)
    let deadline = ContinuousClock.now + .seconds(20)
    fixture.index.beforeEachRead { index in
        guard !store.contains(itemKey), ContinuousClock.now < deadline else { return }
        for entry in oldest {
            try index.upsert(entry)
        }
    }

    // Each change removes one batch itself. One more means that the last
    // cleanup is running and a cancelled one before it has ended.
    try await fixture.service.updateBudgets(Array(repeating: lower, count: limitChanges))
    try await waitUntil { fixture.index.batches.count > limitChanges }
    #expect(await fixture.shownThumbnails([item]) == 1)
    #expect(fixture.index.requestBatches == 0)

    // Once the cleanup is done, new thumbnails make room themselves again.
    try await waitUntil { try fixture.index.totalBytes() <= lower.lowWaterBytes }
    let more = try (1...11).map { try fixture.newItem($0) }
    #expect(await fixture.shownThumbnails(more) == 11)
    #expect(fixture.index.requestBatches == 1)
    #expect(try fixture.index.totalBytes() <= lower.highWaterBytes)
}

@Test func newThumbnailsMakeRoomAgainAfterTheCleanupFails() async throws {
    let fixture = try CacheFixture(
        cached: 4 * batchSize,
        budget: try budget(high: 1_000_000, low: 750_000)
    )
    let index = fixture.index
    // Let the first batch succeed and the first background batch fail.
    fixture.store.onRemoval { removals in
        if removals == batchSize { index.fail(.remove) }
    }
    try await fixture.service.updateBudget(
        try budget(high: 20 * thumbnailBytes, low: 10 * thumbnailBytes)
    )
    try await waitUntil { index.failedRemovals == 1 }
    index.fail()

    #expect(await fixture.shownThumbnails([try fixture.newItem(0)]) == 1)
    #expect(index.requestBatches == 1)
}

@Test func newThumbnailsMakeRoomAgainAfterTheCleanupIsCancelled() async throws {
    let fixture = try CacheFixture(
        cached: 4 * batchSize,
        budget: try budget(high: 1_000_000, low: 750_000)
    )
    // The higher limit is exactly what the lower one's first batch leaves.
    let remaining = Int64(3 * batchSize) * thumbnailBytes
    try await fixture.service.updateBudgets([
        try budget(high: 20 * thumbnailBytes, low: 10 * thumbnailBytes),
        try budget(high: remaining, low: remaining / 2),
    ])

    #expect(await fixture.shownThumbnails([try fixture.newItem(0)]) == 1)
    #expect(fixture.index.requestBatches == 1)
}

@Test func raisingTheLimitStopsARunningCleanup() async throws {
    let count = 40 * batchSize
    let original = try budget(high: 1_000_000, low: 750_000)
    let fixture = try CacheFixture(cached: count, budget: original)
    let lower = try budget(high: 100 * thumbnailBytes, low: 80 * thumbnailBytes)

    let store = fixture.store
    // Without an `await` in here, nothing is removed between the two lines.
    let raised = fixture.duringCleanup { service in
        // If this fails, the limit is wrong below.
        try? service.updateBudget(original)
        return store.removals
    }
    try await fixture.service.updateBudget(lower)
    let removedWhenRaised = try #require(await raised.first { _ in true })
    // Only the batch that was already running came first.
    #expect(removedWhenRaised == 2 * batchSize)
    #expect(await fixture.shownThumbnails([try fixture.newItem(0)]) == 1)
    #expect(store.removals == removedWhenRaised)
    #expect(await fixture.service.currentBudget == original)
}

// MARK: - Emptying the cache (#595)

/// Whether every file has an entry and every entry a file.
private func hasOnlyCountedFiles(_ fixture: CacheFixture) throws -> Bool {
    Set(fixture.store.keys()) == Set(try fixture.index.oldestEntries(limit: .max).map(\.key))
}

@Test func emptyingTheCacheRemovesAllThumbnailsInSmallBatches() async throws {
    let count = 3 * batchSize + 5
    let fixture = try CacheFixture(cached: count, budget: try budget(high: 1_000_000, low: 750_000))
    #expect(try await fixture.service.usedBytes() == Int64(count) * thumbnailBytes)

    try await fixture.service.emptyCache()

    #expect(fixture.store.keys().isEmpty)
    #expect(try fixture.index.oldestEntries(limit: .max).isEmpty)
    #expect(try await fixture.service.usedBytes() == 0)
    #expect(fixture.index.batches.allSatisfy { $0 <= batchSize })
    #expect(await !fixture.service.isRemovingThumbnails)
    // They are made again when they are needed.
    #expect(await fixture.shownThumbnails([fixture.cached[0]]) == 1)
    #expect(fixture.store.keys().count == 1)
}

@Test func thumbnailsAreShownWhileTheCacheIsEmptied() async throws {
    let fixture = try CacheFixture(
        cached: 10 * batchSize, budget: try budget(high: 1_000_000, low: 750_000))
    let newest = try #require(fixture.cached.last)
    let store = fixture.store
    let shown = fixture.duringCleanup { service in
        let result = try? await service.requestThumbnail(for: newest)
        return (cacheHit: result?.cacheHit == true, removals: store.removals,
                isRemoving: service.isRemovingThumbnails)
    }

    try await fixture.service.emptyCache()

    // Without batches, there was nothing to do in between.
    try #require(store.removals > batchSize)
    let first = try #require(await shown.first { _ in true })
    #expect(first.cacheHit)
    // Only the batch that was already running came first.
    #expect(first.removals == 2 * batchSize)
    #expect(first.isRemoving)
    #expect(store.keys().isEmpty)
}

/// One thumbnail is saved between two batches, the other one after the last.
@Test func aThumbnailMadeWhileTheCacheIsEmptiedIsCountedOrGone() async throws {
    let gate = TestGate()
    let fixture = try CacheFixture(
        cached: 5 * batchSize, budget: try budget(high: 1_000_000, low: 750_000),
        generator: TestGenerator { path, _ in
            if path.hasSuffix("new-2.jpg") { gate.wait() }
            return jpeg(tag: 1)
        })
    defer { gate.open() }
    let (early, late) = (try fixture.newItem(1), try fixture.newItem(2))
    let service = fixture.service
    let lateRequest = Task { try await service.requestThumbnail(for: late) }
    try await waitUntil { await service.waitingRequestCount == 1 }
    let index = fixture.index
    let earlyKey = try key(for: early)
    let store = fixture.store
    let made = fixture.duringCleanup { service in
        _ = try? await service.requestThumbnail(for: early)
        return store.contains(earlyKey)
            == ((try? index.oldestEntries(limit: .max).contains { $0.key == earlyKey }) ?? false)
    }

    try await service.emptyCache()

    try #require(store.removals > batchSize)
    #expect(await made.first { _ in true } == true)
    #expect(try hasOnlyCountedFiles(fixture))
    gate.open()
    _ = try await lateRequest.value
    #expect(try hasOnlyCountedFiles(fixture))
    #expect(store.contains(try key(for: late)))
}

@Test func anotherLimitDoesNotStopTheEmptying() async throws {
    let original = try budget(high: 1_000_000, low: 750_000)
    let higher = try budget(high: 2_000_000, low: 1_500_000)
    let fixture = try CacheFixture(cached: 10 * batchSize, budget: original)
    let changed = fixture.duringCleanup { service in
        (try? service.updateBudget(higher)) != nil && service.isRemovingThumbnails
    }

    try await fixture.service.emptyCache()

    try #require(fixture.store.removals > batchSize)
    #expect(await changed.first { _ in true } == true)
    #expect(fixture.store.keys().isEmpty)
    #expect(await fixture.service.currentBudget == higher)
}

@Test func aSecondCallWaitsForTheSameEmptying() async throws {
    let fixture = try CacheFixture(
        cached: 10 * batchSize, budget: try budget(high: 1_000_000, low: 750_000))
    let store = fixture.store
    let again = fixture.duringCleanup { service in
        try? await service.emptyCache()
        return store.keys().count
    }
    try await fixture.service.emptyCache()
    try #require(store.removals > batchSize)
    #expect(await again.first { _ in true } == 0)
}

@Test func emptyingThatIsCutShortLeavesACacheThatWorks() async throws {
    let original = try budget(high: 1_000_000, low: 750_000)
    let fixture = try CacheFixture(cached: 4 * batchSize, budget: original)
    let index = fixture.index
    fixture.store.onRemoval { removals in
        if removals == batchSize { index.fail(.remove) }
    }

    await #expect(throws: ThumbnailCacheError.storageFailure) {
        try await fixture.service.emptyCache()
    }

    index.fail()
    #expect(await !fixture.service.isRemovingThumbnails)
    #expect(try hasOnlyCountedFiles(fixture))
    // As after a restart: another service on the same cache.
    let reopened = ThumbnailService(
        generator: TestGenerator(), fileStore: fixture.store, cacheIndex: index,
        clock: fixture.clock, budget: original)
    #expect(try await reopened.usedBytes() == Int64(3 * batchSize) * thumbnailBytes)
    let left = try #require(fixture.cached.last)
    #expect(try await reopened.requestThumbnail(for: left).cacheHit)
    #expect(try await !reopened.requestThumbnail(for: fixture.cached[0]).cacheHit)
    try await reopened.emptyCache()
    #expect(fixture.store.keys().isEmpty)
}

/// Otherwise it would take up space that nobody knows of.
@Test func aThumbnailThatCannotBeDeletedStaysCountedWhenTheCacheIsEmptied() async throws {
    let fixture = try CacheFixture(cached: 3, budget: try budget(high: 1_000, low: 750))
    let stuck = try key(for: fixture.cached[1])
    fixture.store.makeUndeletable(stuck)
    await #expect(throws: ThumbnailCacheError.storageFailure) {
        try await fixture.service.emptyCache()
    }
    #expect(try fixture.index.entry(for: stuck) != nil)
    // The one before it in the same batch is gone, and nobody counts it anymore.
    #expect(!fixture.store.contains(try key(for: fixture.cached[0])))
    #expect(try hasOnlyCountedFiles(fixture))
    #expect(try await fixture.service.usedBytes() == 2 * thumbnailBytes)
}

@Test func theServiceTellsWhenALowerLimitIsReached() async throws {
    let fixture = try CacheFixture(
        cached: 10 * batchSize, budget: try budget(high: 1_000_000, low: 750_000))
    let lower = try budget(high: 200 * thumbnailBytes, low: 80 * thumbnailBytes)
    try await fixture.service.updateBudget(lower)
    await fixture.service.waitUntilThumbnailsAreRemoved()
    #expect(await !fixture.service.isRemovingThumbnails)
    #expect(try await fixture.service.usedBytes() == lower.lowWaterBytes)
}

// MARK: - Failed cache updates (#134)

@Test func fileThatCannotBeDeletedDoesNotHideNewThumbnails() async throws {
    let limit = 4 * thumbnailBytes
    let fixture = try CacheFixture(
        cached: 4,
        budget: try budget(high: limit, low: 3 * thumbnailBytes)
    )
    let stuck = try key(for: fixture.cached[0])
    fixture.store.makeUndeletable(stuck)

    for number in 0..<8 {
        #expect(await fixture.shownThumbnails([try fixture.newItem(number)]) == 1)
        #expect(try fixture.index.totalBytes() <= limit)
    }
    // Its row is gone, so later cleanups don't try the same file again, and
    // every other old file was removed.
    #expect(try fixture.index.entry(for: stuck) == nil)
    #expect(fixture.store.keys().count <= 5)
}

@Test func failedCleanupDoesNotHideNewThumbnails() async throws {
    let fixture = try CacheFixture(
        cached: 4,
        budget: try budget(high: 4 * thumbnailBytes, low: 3 * thumbnailBytes)
    )
    fixture.index.fail(.remove)
    #expect(await fixture.shownThumbnails([try fixture.newItem(0)]) == 1)

    // The next thumbnail cleans up again.
    fixture.index.fail()
    #expect(await fixture.shownThumbnails([try fixture.newItem(1)]) == 1)
    #expect(try fixture.index.totalBytes() <= 4 * thumbnailBytes)
}

@Test func failedAccessUpdatesDoNotHideCachedThumbnails() async throws {
    let fixture = try CacheFixture(
        cached: 100,
        budget: try budget(high: 1_000_000, low: 750_000),
        accessBatchSize: 4
    )
    fixture.index.fail(.touch)
    #expect(await fixture.shownThumbnails(fixture.cached) == 100)
    // It keeps a limited number of updates and doesn't try on every request.
    #expect(fixture.index.touches.count == 25)
    #expect(fixture.index.touches.allSatisfy { $0 <= 32 })

    // Once updates work again, the most recent accesses are saved.
    fixture.index.fail()
    #expect(await fixture.shownThumbnails(Array(fixture.cached.prefix(4))) == 4)
    let last = try #require(fixture.cached.last)
    let entry = try #require(try fixture.index.entry(for: try key(for: last)))
    #expect(entry.lastAccess >= 1_000_000)
}

@Test func unreadableIndexDoesNotHideThumbnails() async throws {
    let fixture = try CacheFixture(cached: 1, budget: try budget(high: 1_000, low: 750))
    fixture.index.fail(.entry)
    #expect(await fixture.shownThumbnails(fixture.cached) == 1)
    #expect(await fixture.shownThumbnails([try fixture.newItem(0)]) == 1)
}

@Test func thumbnailThatCannotBeCountedIsShownButNotKept() async throws {
    let fixture = try CacheFixture(cached: 0, budget: try budget(high: 1_000, low: 750))
    let item = try fixture.newItem(0)
    fixture.index.fail(.upsert)
    #expect(await fixture.shownThumbnails([item]) == 1)
    // An uncounted file would let the cache grow past its limit.
    #expect(!fixture.store.contains(try key(for: item)))

    fixture.index.fail()
    #expect(await fixture.shownThumbnails([item]) == 1)
    #expect(fixture.store.contains(try key(for: item)))
}
