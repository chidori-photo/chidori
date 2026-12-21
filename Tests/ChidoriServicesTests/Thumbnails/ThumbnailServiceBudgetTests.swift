import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func loweringBudgetEvictsLeastRecentlyUsedEntriesToNewLowWater() async throws {
    let clock = TestClock(10)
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
        clock.advance(1)
    }
    #expect(try index.totalBytes() == 27)
    #expect(try index.entries().count == 3)

    let newBudget = try budget(high: 22, low: 18)
    try await service.updateBudget(newBudget)
    #expect(await service.currentBudget == newBudget)
    #expect(try index.totalBytes() <= 18)
    #expect(try index.entries().count == 2)
    #expect(!index.contains(try key(for: first)))
    #expect(index.contains(try key(for: second)))
    #expect(index.contains(try key(for: third)))
}

@Test func raisingBudgetKeepsExistingEntries() async throws {
    let clock = TestClock(10)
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
    clock.advance(1)
    _ = try await service.requestThumbnail(for: second)
    #expect(try index.entries().count == 2)

    let higher = try budget(high: 1_000, low: 500)
    try await service.updateBudget(higher)
    #expect(await service.currentBudget == higher)
    #expect(try index.entries().count == 2)
    #expect(index.contains(try key(for: first)))
    #expect(index.contains(try key(for: second)))
}

private final class RemoveFailingCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    let base: TestCacheIndex

    init(base: TestCacheIndex) {
        self.base = base
    }

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        try base.entry(for: key)
    }
    func upsert(_ entry: ThumbnailCacheEntry) throws {
        try base.upsert(entry)
    }
    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        try base.touch(keys: keys, at: timestamp)
    }
    func entries() throws -> [ThumbnailCacheEntry] {
        try base.entries()
    }
    func totalBytes() throws -> Int64 {
        try base.totalBytes()
    }
    func remove(keys: [ThumbnailKey]) throws {
        throw ThumbnailCacheError.storageFailure
    }
}

@Test func failedBudgetEvictionKeepsPreviousBudget() async throws {
    let clock = TestClock(10)
    let generator = TestGenerator()
    let store = TestFileStore()
    let baseIndex = TestCacheIndex()
    let index = RemoveFailingCacheIndex(base: baseIndex)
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
        clock.advance(1)
    }
    #expect(try baseIndex.entries().count == 3)

    let newBudget = try budget(high: 22, low: 18)
    do {
        try await service.updateBudget(newBudget)
        Issue.record("expected storage failure")
    } catch let error as ThumbnailCacheError {
        #expect(error == .storageFailure)
    }
    #expect(await service.currentBudget == oldBudget)
}

@Test func serviceDefaultsToEightConcurrentGenerations() async throws {
    let service = ThumbnailService(
        generator: TestGenerator(),
        fileStore: TestFileStore(),
        cacheIndex: TestCacheIndex(),
        clock: TestClock(10),
        budget: try budget(high: 1_000, low: 500)
    )
    #expect(await service.currentConcurrencyLimit == 8)
}
