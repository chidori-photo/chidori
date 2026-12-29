// Covers features/thumbnails/thumbnail-cache-settings.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

@Test func loweringBudgetEvictsLeastRecentlyUsedEntriesToNewLowWater() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator()
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000, low: 500)
    )
    let first = try request(itemID: 1, path: "first.jpg")
    let second = try request(itemID: 2, path: "second.jpg")
    let third = try request(itemID: 3, path: "third.jpg")
    for item in [first, second, third] {
        _ = try await service.requestThumbnail(for: item)
        clock.advance(by: 1)
    }
    #expect(try index.totalBytes() == 27)
    #expect(try index.oldestEntries(limit: .max).count == 3)

    let newBudget = try budget(high: 22, low: 18)
    try await service.updateBudget(newBudget)
    #expect(await service.currentBudget == newBudget)
    #expect(try index.totalBytes() <= 18)
    #expect(try index.oldestEntries(limit: .max).count == 2)
    #expect(!index.contains(try key(for: first)))
    #expect(index.contains(try key(for: second)))
    #expect(index.contains(try key(for: third)))
}

@Test func raisingBudgetKeepsExistingEntries() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator()
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 22, low: 18)
    )
    let first = try request(itemID: 1, path: "first.jpg")
    let second = try request(itemID: 2, path: "second.jpg")
    _ = try await service.requestThumbnail(for: first)
    clock.advance(by: 1)
    _ = try await service.requestThumbnail(for: second)
    #expect(try index.oldestEntries(limit: .max).count == 2)

    let higher = try budget(high: 1_000, low: 500)
    try await service.updateBudget(higher)
    #expect(await service.currentBudget == higher)
    #expect(try index.oldestEntries(limit: .max).count == 2)
    #expect(index.contains(try key(for: first)))
    #expect(index.contains(try key(for: second)))
}

@Test func failedBudgetEvictionKeepsPreviousBudget() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator()
    let store = TestFileStore()
    let baseIndex = TestCacheIndex()
    let index = ObservedCacheIndex(baseIndex)
    index.fail(.remove)
    let oldBudget = try budget(high: 1_000, low: 500)
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: oldBudget
    )
    for itemID in 1...3 {
        _ = try await service.requestThumbnail(
            for: try request(itemID: Int64(itemID), path: "item-\(itemID).jpg")
        )
        clock.advance(by: 1)
    }
    #expect(try baseIndex.oldestEntries(limit: .max).count == 3)

    let newBudget = try budget(high: 22, low: 18)
    do {
        try await service.updateBudget(newBudget)
        Issue.record("expected storage failure")
    } catch let error as ThumbnailCacheError {
        #expect(error == .storageFailure)
    }
    #expect(await service.currentBudget == oldBudget)
}

@Test func serviceDefaultsToSixteenConcurrentGenerations() async throws {
    let service = ThumbnailService(
        generator: TestGenerator(),
        fileStore: TestFileStore(),
        cacheIndex: TestCacheIndex(),
        clock: FakeClock(10),
        budget: try budget(high: 1_000, low: 500)
    )
    #expect(await service.currentConcurrencyLimit == 16)
}
