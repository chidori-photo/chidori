// Covers features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A service whose generator, cache and index a test can look into.
private struct Setup {
    let generator: TestGenerator
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service: ThumbnailService

    init(maxConcurrentGenerations: Int = 8, operation: @escaping TestGenerator.Operation) throws {
        generator = TestGenerator(operation: operation)
        service = ThumbnailService(
            generator: generator,
            fileStore: store,
            cacheIndex: index,
            clock: TestClock(10),
            budget: try budget(high: 1_000_000, low: 500_000),
            maxConcurrentGenerations: maxConcurrentGenerations
        )
    }

    /// Starts a request, and returns once its thumbnail is being generated.
    ///
    /// Swift runs tasks in any order. So requests whose order matters are
    /// started one by one, each after the service has the one before.
    func start(_ item: ThumbnailRequest) async throws -> Task<ThumbnailResult, any Error> {
        let task = Task { try await service.requestThumbnail(for: item) }
        try await generator.waitUntilStarted(item.absolutePath)
        return task
    }

    /// Starts a request, and returns once it is in the queue.
    func queue(
        _ item: ThumbnailRequest, _ priority: ThumbnailPriority = .visible
    ) async throws -> Task<ThumbnailResult, any Error> {
        let count = await service.queuedJobCount
        let task = Task { try await service.requestThumbnail(for: item, priority: priority) }
        try await waitUntil { await service.queuedJobCount == count + 1 }
        return task
    }

    /// Starts a request for a thumbnail that another one waits for already, and
    /// returns once both wait for it.
    func join(_ item: ThumbnailRequest) async throws -> Task<ThumbnailResult, any Error> {
        let count = await service.waitingRequestCount
        let task = Task { try await service.requestThumbnail(for: item) }
        try await waitUntil { await service.waitingRequestCount == count + 1 }
        return task
    }
}

private func expectCancellation(of task: Task<ThumbnailResult, any Error>) async {
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func cancelledActiveJobDoesNotCacheEvenIfGeneratorIgnoresCancellation() async throws {
    let setup = try Setup { _, _, _ in
        await waitUntilCanceled()
        return jpeg(tag: 13)
    }
    let item = try request(itemID: 1, path: "ignored-cancel.jpg")
    let itemKey = try key(for: item)
    let task = try await setup.start(item)
    task.cancel()
    await expectCancellation(of: task)
    #expect(!setup.store.contains(itemKey))
    #expect(!setup.index.contains(itemKey))
}

@Test func identicalConcurrentRequestsShareOneGeneration() async throws {
    let gate = TestGate()
    let setup = try Setup { _, _, _ in
        await gate.wait()
        return jpeg(tag: 4)
    }
    let item = try request(itemID: 1, path: "shared.jpg")
    let itemKey = try key(for: item)

    let taskA = try await setup.start(item)
    let taskB = try await setup.join(item)
    gate.open()
    let resultA = try await taskA.value
    let resultB = try await taskB.value
    #expect(resultA.data == jpeg(tag: 4))
    #expect(resultB.data == jpeg(tag: 4))
    #expect(!resultA.cacheHit)
    #expect(!resultB.cacheHit)
    #expect(setup.generator.calls().count == 1)
    #expect(setup.store.keys() == [itemKey])
    #expect(setup.index.upserts() == [itemKey])
}

@Test func boundedConcurrencyAndVisiblePriorityOrdering() async throws {
    let blockerGate = TestGate()
    let setup = try Setup(maxConcurrentGenerations: 1) { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 5)
    }
    let tasks = [
        try await setup.start(request(itemID: 1, path: "blocker.jpg")),
        try await setup.queue(request(itemID: 2, path: "prefetch.jpg"), .prefetch),
        try await setup.queue(request(itemID: 3, path: "visible.jpg"), .visible),
        try await setup.queue(request(itemID: 4, path: "fourth.jpg"), .prefetch),
    ]
    blockerGate.open()
    for task in tasks {
        _ = try await task.value
    }

    #expect(setup.generator.calls() == [
        "/Volumes/library/blocker.jpg", "/Volumes/library/visible.jpg",
        "/Volumes/library/prefetch.jpg", "/Volumes/library/fourth.jpg",
    ])
    #expect(setup.generator.maxActive() == 1)
}

@Test func visibleRequestPromotesAQueuedPrefetchJobItJoins() async throws {
    let blockerGate = TestGate()
    let setup = try Setup(maxConcurrentGenerations: 1) { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 14)
    }
    let shared = try request(itemID: 3, path: "shared.jpg")
    let tasks = [
        try await setup.start(request(itemID: 1, path: "blocker.jpg")),
        try await setup.queue(request(itemID: 2, path: "prefetch-first.jpg"), .prefetch),
        try await setup.queue(shared, .prefetch),
        try await setup.join(shared),
    ]
    blockerGate.open()
    for task in tasks {
        _ = try await task.value
    }

    #expect(setup.generator.calls() == [
        "/Volumes/library/blocker.jpg", "/Volumes/library/shared.jpg",
        "/Volumes/library/prefetch-first.jpg",
    ])
}

@Test func boundedConcurrencyActiveCountNeverExceedsLimit() async throws {
    let gate = TestGate()
    let setup = try Setup(maxConcurrentGenerations: 2) { _, _, _ in
        await gate.wait()
        return jpeg(tag: 1)
    }
    // Any two of them may get the two places.
    let tasks = try (1...4).map { number in
        let item = try request(itemID: Int64(number), path: "item\(number).jpg")
        return Task { try await setup.service.requestThumbnail(for: item) }
    }
    try await waitUntil {
        await setup.service.queuedJobCount == 2 && setup.generator.calls().count == 2
    }
    #expect(setup.generator.maxActive() == 2)
    gate.open()
    for task in tasks {
        _ = try await task.value
    }
    #expect(setup.generator.maxActive() == 2)
    #expect(setup.generator.calls().count == 4)
}

@Test func cancellingQueuedRequestNeverGenerates() async throws {
    let blockerGate = TestGate()
    let setup = try Setup(maxConcurrentGenerations: 1) { path, _, _ in
        if path.hasSuffix("blocker.jpg") {
            await blockerGate.wait()
        }
        return jpeg(tag: 2)
    }
    let queued = try request(itemID: 2, path: "queued.jpg")
    let blockerTask = try await setup.start(request(itemID: 1, path: "blocker.jpg"))
    let queuedTask = try await setup.queue(queued)
    queuedTask.cancel()
    try await waitUntil { await setup.service.queuedJobCount == 0 }
    blockerGate.open()
    _ = try await blockerTask.value
    await expectCancellation(of: queuedTask)
    #expect(setup.generator.calls() == ["/Volumes/library/blocker.jpg"])
    #expect(!setup.store.contains(try key(for: queued)))
}

@Test func cancellingActiveSoleWaiterCancelsJob() async throws {
    // Ends only when the service cancels the job, which happens a moment after
    // the request was cancelled.
    let setup = try Setup { _, _, _ in
        await waitUntilCanceled()
        try Task.checkCancellation()
        return jpeg(tag: 6)
    }
    let item = try request(itemID: 1, path: "active.jpg")
    let task = try await setup.start(item)
    task.cancel()
    await expectCancellation(of: task)
    #expect(!setup.store.contains(try key(for: item)))
    #expect(setup.index.upserts().isEmpty)
}

@Test func cancellingOneWaiterKeepsSharedGenerationForTheOther() async throws {
    let gate = TestGate()
    let setup = try Setup { _, _, _ in
        await gate.wait()
        return jpeg(tag: 7)
    }
    let item = try request(itemID: 1, path: "shared-cancel.jpg")
    let firstTask = try await setup.start(item)
    let secondTask = try await setup.join(item)
    firstTask.cancel()
    try await waitUntil { await setup.service.waitingRequestCount == 1 }
    gate.open()
    let second = try await secondTask.value
    #expect(second.data == jpeg(tag: 7))
    await expectCancellation(of: firstTask)
    #expect(setup.generator.calls().count == 1)
    #expect(setup.store.contains(try key(for: item)))
}
