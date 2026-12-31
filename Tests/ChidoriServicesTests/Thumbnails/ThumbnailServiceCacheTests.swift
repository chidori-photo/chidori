// Covers features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

@Test func fileHitWithoutIndexRowRebuildsIndexRow() async throws {
    let clock = FakeClock(42)
    let generator = TestGenerator()
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let item = try request(itemID: 1, path: "orphan-file.jpg")
    let itemKey = try key(for: item)
    let data = jpeg(tag: 11)
    try store.writeThumbnail(data, for: itemKey)
    #expect(!index.contains(itemKey))

    let result = try await service.requestThumbnail(for: item)
    #expect(result.data == data)
    #expect(result.cacheHit)
    #expect(generator.calls().isEmpty)
    let entry = try #require(try index.entry(for: itemKey))
    #expect(entry.key == itemKey)
    #expect(entry.itemID == 1)
    #expect(entry.fileSize == Int64(data.count))
    #expect(entry.lastAccess == 42)
    #expect(entry.spec == .current)
    #expect(try index.totalBytes() == Int64(data.count))
}

@Test func generatorFailurePropagatesAndAllowsRetry() async throws {
    let clock = FakeClock(10)
    let counter = TestCounter()
    let generator = TestGenerator { _, _ in
        if counter.increment() == 1 {
            throw ImageDecodingError.unreadable
        }
        return jpeg(tag: 12)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let item = try request(itemID: 1, path: "retry.jpg")
    let itemKey = try key(for: item)
    do {
        _ = try await service.requestThumbnail(for: item)
        Issue.record("expected unreadable")
    } catch let error as ImageDecodingError {
        #expect(error == .unreadable)
    }
    #expect(!store.contains(itemKey))
    #expect(!index.contains(itemKey))

    let retried = try await service.requestThumbnail(for: item)
    #expect(retried.data == jpeg(tag: 12))
    #expect(retried.cacheHit == false)
    #expect(store.contains(itemKey))
    #expect(index.contains(itemKey))
    #expect(generator.calls().count == 2)
}

@Test func cacheMissRemovesStaleIndexRowEvenWhenGenerationFails() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator { _, _ in
        throw ImageDecodingError.unreadable
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let item = try request(itemID: 1, path: "stale-row.jpg")
    let itemKey = try key(for: item)
    try index.upsert(
        try ThumbnailCacheEntry(
            key: itemKey, itemID: 1, spec: .current, editVersion: 0, fileSize: 9, lastAccess: 10
        )
    )
    do {
        _ = try await service.requestThumbnail(for: item)
        Issue.record("expected unreadable")
    } catch let error as ImageDecodingError {
        #expect(error == .unreadable)
    }
    #expect(!index.contains(itemKey))
    #expect(try index.totalBytes() == 0)
}

@Test func cacheHitSkipsGenerationAndBatchesAccessUpdates() async throws {
    let clock = FakeClock(100)
    let generator = TestGenerator()
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        accessBatchSize: 2
    )
    let first = try request(itemID: 1, path: "a.jpg")
    let second = try request(itemID: 2, path: "b.jpg")
    let keyA = try key(for: first)
    let keyB = try key(for: second)
    let cached = jpeg(tag: 9)
    try store.writeThumbnail(cached, for: keyA)
    let now = clock.nowMilliseconds()
    let entryA = try ThumbnailCacheEntry(
        key: keyA, itemID: 1, spec: .current, editVersion: 0, fileSize: Int64(cached.count), lastAccess: now
    )
    try index.upsert(entryA)
    let entryB = try ThumbnailCacheEntry(
        key: keyB, itemID: 2, spec: .current, editVersion: 0, fileSize: 8, lastAccess: now
    )
    try index.setEntry(entryB)
    try store.writeThumbnail(jpeg(tag: 8), for: keyB)

    let resultA = try await service.requestThumbnail(for: first)
    #expect(resultA.data == cached)
    #expect(resultA.key == keyA)
    #expect(resultA.cacheHit)
    #expect(generator.calls().isEmpty)
    #expect(index.touches().isEmpty)

    clock.set(200)
    let resultB = try await service.requestThumbnail(for: second)
    #expect(resultB.data == jpeg(tag: 8))
    #expect(resultB.cacheHit)
    #expect(index.touches().count == 1)
    let touch = try #require(index.touches().first)
    #expect(touch.0 == [keyA, keyB])
    #expect(touch.1 == 200)
}

@Test func explicitAccessFlushWritesPendingBatch() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator()
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        accessBatchSize: 5
    )
    let item = try request(itemID: 1, path: "a.jpg")
    let itemKey = try key(for: item)
    try store.writeThumbnail(jpeg(tag: 3), for: itemKey)
    try index.upsert(
        try ThumbnailCacheEntry(
            key: itemKey, itemID: 1, spec: .current, editVersion: 0, fileSize: 9, lastAccess: 10
        )
    )

    _ = try await service.requestThumbnail(for: item)
    #expect(index.touches().isEmpty)
    clock.set(77)
    try await service.flushAccessUpdates()
    #expect(index.touches().count == 1)
    #expect(index.touches().first?.0 == [itemKey])
    #expect(index.touches().first?.1 == 77)

    // A second flush with no pending updates does not write again.
    try await service.flushAccessUpdates()
    #expect(index.touches().count == 1)
}

@Test func bundleEvictsLeastRecentlyUsedEntriesDownToLowWater() async throws {
    let clock = FakeClock(1_000)
    let generator = TestGenerator { path, _ in
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let tag = UInt8((name.unicodeScalars.first?.value ?? 0) % 250)
        return jpeg(tag: tag)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    // Each generated JPEG is 9 bytes; high 22, low 18 evicts one entry
    // (the least recently accessed) when a third entry pushes the total to 27.
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 22, low: 18)
    )
    let first = try request(itemID: 1, path: "a.jpg")
    let second = try request(itemID: 2, path: "b.jpg")
    let third = try request(itemID: 3, path: "c.jpg")
    let firstResult = try await service.requestThumbnail(for: first)
    clock.set(2_000)
    let secondResult = try await service.requestThumbnail(for: second)
    // Touch the first entry so the second is the least recently accessed.
    clock.set(3_000)
    _ = try await service.requestThumbnail(for: first)
    try await service.flushAccessUpdates()
    clock.set(4_000)
    let thirdResult = try await service.requestThumbnail(for: third)

    #expect(firstResult.data != secondResult.data)
    #expect(thirdResult.data.count == 9)
    #expect(!store.contains(secondResult.key))
    #expect(!index.contains(secondResult.key))
    #expect(store.contains(firstResult.key))
    #expect(store.contains(thirdResult.key))
    #expect(try index.totalBytes() <= 22)
}

@Test func missingFileWithIndexRowRegeneratesAndHealsCache() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator { _, _ in jpeg(tag: 5) }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let item = try request(itemID: 1, path: "gap.jpg")
    let itemKey = try key(for: item)
    try index.upsert(
        try ThumbnailCacheEntry(
            key: itemKey, itemID: 1, spec: .current, editVersion: 0, fileSize: 9, lastAccess: 10
        )
    )
    let result = try await service.requestThumbnail(for: item)
    #expect(!result.cacheHit)
    #expect(result.data == jpeg(tag: 5))
    #expect(store.contains(itemKey))
    #expect(generator.calls().count == 1)
}

/// The catalog's item of the thumbnail that `item` asks for.
private func catalogItem(of item: ThumbnailRequest) throws -> MediaItem {
    try MediaItem(
        id: item.itemID, volumeID: item.volumeID, folderID: 1, kind: .photo, path: item.relativePath,
        metadata: .photo(PhotoMetadata()), fileSize: item.fileSize, modifiedAt: item.modifiedAt,
        dateAdded: 1, contentFingerprint: nil
    )
}

/// Looking into the cache and making a thumbnail must agree on its key.
@Test func aThumbnailIsFoundInTheCacheOnceItWasMade() async throws {
    let generator = TestGenerator()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator, fileStore: TestFileStore(), cacheIndex: index, clock: FakeClock(),
        budget: try budget(high: 1_000_000, low: 500_000))
    let wanted = try request(itemID: 3, path: "a.jpg", volumeID: 2, fileSize: 40, modifiedAt: 50)
    let item = try catalogItem(of: wanted)
    #expect(try await service.cachedThumbnail(for: item) == nil)
    #expect(generator.calls().isEmpty)

    let made = try await service.requestThumbnail(for: wanted)
    let found = try #require(try await service.cachedThumbnail(for: item))
    #expect(found == ThumbnailResult(data: made.data, key: made.key, cacheHit: true))
    // Its use counts, or the cache would drop it as if nobody had looked at it.
    try await service.flushAccessUpdates()
    #expect(index.touches().map(\.0) == [[made.key]])
}

@Test func aPhotoScrolledAwayIsNotLookedUpInTheCache() async throws {
    let service = ThumbnailService(
        generator: TestGenerator(), fileStore: TestFileStore(), cacheIndex: TestCacheIndex(),
        clock: FakeClock(), budget: try budget(high: 1_000_000, low: 500_000))
    let wanted = try request(itemID: 1, path: "a.jpg")
    let item = try catalogItem(of: wanted)
    _ = try await service.requestThumbnail(for: wanted)
    let (waitingToStart, start) = AsyncStream.makeStream(of: Void.self)
    let gone = Task {
        // Cancelled before it goes on, once the test says so.
        for await _ in waitingToStart { break }
        return try await service.cachedThumbnail(for: item)
    }
    gone.cancel()
    start.finish()
    await #expect(throws: CancellationError.self) { try await gone.value }
}

/// Two photos that look alike to a listing have the same key after they swapped places
/// (decision 0012). Only the item tells whose thumbnail it is.
@Test(arguments: [true, false])
func thumbnailOfAnotherItemIsMadeAgain(canBeRemoved: Bool) async throws {
    let content = TestCounter()
    let generator = TestGenerator { _, _ in jpeg(tag: UInt8(content.increment())) }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator, fileStore: store, cacheIndex: index, clock: FakeClock(),
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let old = try request(itemID: 1, path: "place.jpg")
    let new = try request(itemID: 2, path: "place.jpg")
    #expect(try await service.requestThumbnail(for: old).data == jpeg(tag: 1))
    if !canBeRemoved { store.makeUndeletable(try key(for: old)) }

    #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 2))
    let again = try await service.requestThumbnail(for: new)
    #expect(again.data == jpeg(tag: 2))
    #expect(again.cacheHit)
    #expect(try index.entry(for: key(for: new))?.itemID == 2)
    #expect(generator.calls().count == 2)
}

/// One that is being made may have read the photo that was there before.
@Test(.timeLimit(.minutes(1)))
func thumbnailThatIsBeingMadeForAnotherItemIsNotShared() async throws {
    let gate = TestGate()
    defer { gate.open() }
    let count = TestCounter()
    let generator = TestGenerator { _, _ in
        let number = count.increment()
        if number == 1 { gate.wait() }
        return jpeg(tag: UInt8(number))
    }
    let service = ThumbnailService(
        generator: generator, fileStore: TestFileStore(), cacheIndex: TestCacheIndex(), clock: FakeClock(),
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let old = try request(itemID: 1, path: "place.jpg")
    let new = try request(itemID: 2, path: "place.jpg")
    let first = Task { try await service.requestThumbnail(for: old) }
    try await generator.waitUntilStarted(old.absolutePath)
    #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 2))
    gate.open()
    #expect(try await first.value.data == jpeg(tag: 1))
    // The late one took the place in the cache, but not for the new item.
    #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 3))
}
