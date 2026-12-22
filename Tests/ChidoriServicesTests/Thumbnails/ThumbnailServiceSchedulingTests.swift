import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func cancelledActiveJobDoesNotCacheEvenIfGeneratorIgnoresCancellation() async throws {
    let clock = TestClock(10)
    let gate = TestGate()
    let generator = TestGenerator { _, _, _ in
        await gate.wait()
        return jpeg(tag: 13)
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
    let item = try request(itemID: 1, path: "ignored-cancel.jpg")
    let itemKey = try key(for: item)
    let task = Task { try await service.requestThumbnail(for: item) }
    await generator.waitUntilStarted("/Volumes/library/ignored-cancel.jpg")
    task.cancel()
    gate.open()
    do {
        _ = try await task.value
        Issue.record("expected cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
    #expect(!store.contains(itemKey))
    #expect(!index.contains(itemKey))
}

@Test func identicalConcurrentRequestsShareOneGeneration() async throws {
    let clock = TestClock(10)
    let gate = TestGate()
    let generator = TestGenerator { path, _, _ in
        await gate.wait()
        return jpeg(tag: 4)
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
    let item = try request(itemID: 1, path: "shared.jpg")
    let itemKey = try key(for: item)

    let taskA = Task { try await service.requestThumbnail(for: item) }
    await generator.waitUntilStarted("/Volumes/library/shared.jpg")
    let taskB = Task { try await service.requestThumbnail(for: item) }
    // Give taskB a moment to join the in-flight job before releasing.
    try await Task.sleep(nanoseconds: 20_000_000)
    gate.open()
    let resultA = try await taskA.value
    let resultB = try await taskB.value
    #expect(resultA.data == jpeg(tag: 4))
    #expect(resultB.data == jpeg(tag: 4))
    #expect(!resultA.cacheHit)
    #expect(!resultB.cacheHit)
    #expect(generator.calls().count == 1)
    #expect(store.keys() == [itemKey])
    #expect(index.upserts() == [itemKey])
}

@Test func boundedConcurrencyAndVisiblePriorityOrdering() async throws {
    let clock = TestClock(10)
    let blockerGate = TestGate()
    let generator = TestGenerator { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 5)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        maxConcurrentGenerations: 1
    )
    let blocker = try request(itemID: 1, path: "blocker.jpg")
    let prefetch = try request(itemID: 2, path: "prefetch.jpg")
    let visible = try request(itemID: 3, path: "visible.jpg")
    let fourth = try request(itemID: 4, path: "fourth.jpg")

    let blockerTask = Task { try await service.requestThumbnail(for: blocker, priority: .visible) }
    await generator.waitUntilStarted("/Volumes/library/blocker.jpg")

    let prefetchTask = Task { try await service.requestThumbnail(for: prefetch, priority: .prefetch) }
    let visibleTask = Task { try await service.requestThumbnail(for: visible, priority: .visible) }
    let fourthTask = Task { try await service.requestThumbnail(for: fourth, priority: .prefetch) }
    try await Task.sleep(nanoseconds: 20_000_000)
    blockerGate.open()
    _ = try await blockerTask.value
    _ = try await visibleTask.value
    _ = try await prefetchTask.value
    _ = try await fourthTask.value

    let calls = generator.calls()
    #expect(calls.count == 4)
    #expect(calls[0].hasSuffix("blocker.jpg"))
    #expect(calls[1].hasSuffix("visible.jpg"))
    #expect(calls[2].hasSuffix("prefetch.jpg"))
    #expect(calls[3].hasSuffix("fourth.jpg"))
    #expect(generator.maxActive() == 1)
}

@Test func visibleRequestPromotesAQueuedPrefetchJobItJoins() async throws {
    let clock = TestClock(10)
    let blockerGate = TestGate()
    let generator = TestGenerator { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 14)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        maxConcurrentGenerations: 1
    )
    let blocker = try request(itemID: 1, path: "blocker.jpg")
    let prefetchFirst = try request(itemID: 2, path: "prefetch-first.jpg")
    let shared = try request(itemID: 3, path: "shared.jpg")

    let blockerTask = Task { try await service.requestThumbnail(for: blocker) }
    await generator.waitUntilStarted("/Volumes/library/blocker.jpg")

    let firstPrefetchTask = Task {
        try await service.requestThumbnail(for: prefetchFirst, priority: .prefetch)
    }
    let sharedPrefetchTask = Task {
        try await service.requestThumbnail(for: shared, priority: .prefetch)
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    let visibleJoinTask = Task {
        try await service.requestThumbnail(for: shared, priority: .visible)
    }
    try await Task.sleep(nanoseconds: 20_000_000)
    blockerGate.open()
    _ = try await blockerTask.value
    _ = try await visibleJoinTask.value
    _ = try await sharedPrefetchTask.value
    _ = try await firstPrefetchTask.value

    let calls = generator.calls()
    #expect(calls.count == 3)
    #expect(calls[0].hasSuffix("blocker.jpg"))
    #expect(calls[1].hasSuffix("shared.jpg"))
    #expect(calls[2].hasSuffix("prefetch-first.jpg"))
}

@Test func boundedConcurrencyActiveCountNeverExceedsLimit() async throws {
    let clock = TestClock(10)
    let gates = (1...4).map { _ in TestGate() }
    let generator = TestGenerator { path, _, _ in
        let suffix = path.split(separator: "/").last.map(String.init) ?? ""
        let number = Int(suffix.dropFirst(4).dropLast(4)) ?? 1
        await gates[number - 1].wait()
        return jpeg(tag: UInt8(number))
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        maxConcurrentGenerations: 2
    )
    let requests = try (1...4).map { try request(itemID: Int64($0), path: "item\($0).jpg") }
    let tasks = requests.map { item in
        Task { try await service.requestThumbnail(for: item) }
    }
    await generator.waitUntilStarted("/Volumes/library/item1.jpg")
    await generator.waitUntilStarted("/Volumes/library/item2.jpg")
    try await Task.sleep(nanoseconds: 20_000_000)
    #expect(generator.maxActive() == 2)
    for gate in gates {
        gate.open()
    }
    for task in tasks {
        _ = try await task.value
    }
    #expect(generator.maxActive() == 2)
    #expect(generator.calls().count == 4)
}

@Test func cancellingQueuedRequestNeverGenerates() async throws {
    let clock = TestClock(10)
    let blockerGate = TestGate()
    let generator = TestGenerator { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 2)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000),
        maxConcurrentGenerations: 1
    )
    let blocker = try request(itemID: 1, path: "blocker.jpg")
    let queued = try request(itemID: 2, path: "queued.jpg")
    let blockerTask = Task { try await service.requestThumbnail(for: blocker) }
    await generator.waitUntilStarted("/Volumes/library/blocker.jpg")
    let queuedTask = Task { try await service.requestThumbnail(for: queued) }
    try await Task.sleep(nanoseconds: 20_000_000)
    queuedTask.cancel()
    blockerGate.open()
    _ = try await blockerTask.value
    do {
        _ = try await queuedTask.value
        Issue.record("expected cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
    #expect(!generator.calls().contains("/Volumes/library/queued.jpg"))
    #expect(!store.contains(try key(for: queued)))
}

@Test func cancellingActiveSoleWaiterCancelsJob() async throws {
    let clock = TestClock(10)
    // Ends only when the service cancels the job, which happens a moment after
    // the request was cancelled.
    let generator = TestGenerator { _, _, _ in
        try await Task.sleep(for: .seconds(60))
        return jpeg(tag: 6)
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
    let item = try request(itemID: 1, path: "active.jpg")
    let task = Task { try await service.requestThumbnail(for: item) }
    await generator.waitUntilStarted("/Volumes/library/active.jpg")
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("expected cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
    #expect(!store.contains(try key(for: item)))
    #expect(index.upserts().isEmpty)
}

@Test func cancellingOneWaiterKeepsSharedGenerationForTheOther() async throws {
    let clock = TestClock(10)
    let gate = TestGate()
    let generator = TestGenerator { _, _, _ in
        await gate.wait()
        return jpeg(tag: 7)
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
    let item = try request(itemID: 1, path: "shared-cancel.jpg")
    let firstTask = Task { try await service.requestThumbnail(for: item) }
    await generator.waitUntilStarted("/Volumes/library/shared-cancel.jpg")
    let secondTask = Task { try await service.requestThumbnail(for: item) }
    try await Task.sleep(nanoseconds: 20_000_000)
    firstTask.cancel()
    gate.open()
    let second = try await secondTask.value
    #expect(second.data == jpeg(tag: 7))
    #expect(generator.calls().count == 1)
    #expect(store.contains(try key(for: item)))
}
