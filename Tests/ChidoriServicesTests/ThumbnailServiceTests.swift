import Foundation
import Testing
import ChidoriDomain
import ChidoriServices

private func request(
    itemID: Int64,
    path: String,
    kind: MediaKind = .photo,
    volumeID: Int64 = 1,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    editVersion: Int64 = 0
) throws -> ThumbnailRequest {
    try ThumbnailRequest(
        itemID: itemID,
        kind: kind,
        absolutePath: "/Volumes/library/\(path)",
        volumeID: volumeID,
        relativePath: try RelativePath("Library/\(path)"),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        editVersion: editVersion
    )
}

private func jpeg(tag: UInt8) -> Data {
    Data([0xFF, 0xD8, 0xFF, 0xE0, tag, 0x01, 0x02, 0xFF, 0xD9])
}

private func key(for request: ThumbnailRequest, spec: ThumbnailSpec = .current) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: spec,
        volumeID: request.volumeID,
        path: request.relativePath,
        fileSize: request.fileSize,
        modifiedAt: request.modifiedAt,
        editVersion: request.editVersion
    )
}

private final class TestClock: CatalogClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64

    init(_ value: Int64 = 10) {
        self.value = value
    }

    func nowMilliseconds() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: Int64) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func advance(_ delta: Int64) {
        lock.lock()
        value += delta
        lock.unlock()
    }
}

private final class TestGenerator: ThumbnailGenerator, @unchecked Sendable {
    typealias Operation = @Sendable (String, MediaKind, ThumbnailSpec) async throws -> Data

    private let lock = NSLock()
    private let operation: Operation
    private var recordedCalls: [String] = []
    private var activeCount = 0
    private var highestActive = 0
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(
        operation: @escaping Operation = { _, _, _ in jpeg(tag: 1) }
    ) {
        self.operation = operation
    }

    private func beginCall(path: String) -> [CheckedContinuation<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        recordedCalls.append(path)
        activeCount += 1
        highestActive = max(highestActive, activeCount)
        return startWaiters.removeValue(forKey: path) ?? []
    }

    private func endCall() {
        lock.lock()
        activeCount -= 1
        lock.unlock()
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        let waiters = beginCall(path: path)
        for waiter in waiters {
            waiter.resume()
        }
        defer { endCall() }
        return try await operation(path, kind, spec)
    }

    func calls() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func maxActive() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return highestActive
    }

    private func hasStarted(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls.contains(path)
    }

    func waitUntilStarted(_ path: String) async {
        for _ in 0..<200 {
            if hasStarted(path) {
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

private final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private final class TestFileStore: ThumbnailFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = files[key.hex] else { return nil }
        guard data.count >= 4, data.first == 0xFF, data.last == 0xD9 else {
            files.removeValue(forKey: key.hex)
            return nil
        }
        return data
    }

    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
        guard data.count >= 4, data.first == 0xFF, data.last == 0xD9 else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        files[key.hex] = data
        lock.unlock()
    }

    func removeThumbnail(for key: ThumbnailKey) throws {
        lock.lock()
        files.removeValue(forKey: key.hex)
        lock.unlock()
    }

    func contains(_ key: ThumbnailKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return files[key.hex] != nil
    }

    func setRaw(_ data: Data?, for key: ThumbnailKey) {
        lock.lock()
        if let data {
            files[key.hex] = data
        } else {
            files.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func keys() -> [ThumbnailKey] {
        lock.lock()
        let hexes = Array(files.keys)
        lock.unlock()
        return hexes.compactMap { try? ThumbnailKey(hex: $0) }
    }
}

private final class TestCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: ThumbnailCacheEntry] = [:]
    private var recordedUpserts: [ThumbnailKey] = []
    private var recordedTouches: [([ThumbnailKey], Int64)] = []
    private var recordedRemovals: [[ThumbnailKey]] = []

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return rows[key.hex]
    }

    func upsert(_ entry: ThumbnailCacheEntry) throws {
        lock.lock()
        rows[entry.key.hex] = entry
        recordedUpserts.append(entry.key)
        lock.unlock()
    }

    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        guard timestamp >= 0 else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        defer { lock.unlock() }
        recordedTouches.append((keys, timestamp))
        for key in keys {
            guard let old = rows[key.hex] else { continue }
            rows[key.hex] = try ThumbnailCacheEntry(
                key: old.key,
                itemID: old.itemID,
                spec: old.spec,
                editVersion: old.editVersion,
                fileSize: old.fileSize,
                lastAccess: timestamp
            )
        }
    }

    func entries() throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        return rows.values.sorted {
            ($0.lastAccess, $0.key.hex) < ($1.lastAccess, $1.key.hex)
        }
    }

    func totalBytes() throws -> Int64 {
        try entries().reduce(0) { $0 + $1.fileSize }
    }

    func remove(keys: [ThumbnailKey]) throws {
        lock.lock()
        recordedRemovals.append(keys)
        for key in keys {
            rows.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func upserts() -> [ThumbnailKey] {
        lock.lock()
        defer { lock.unlock() }
        return recordedUpserts
    }

    func touches() -> [([ThumbnailKey], Int64)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTouches
    }

    func removals() -> [[ThumbnailKey]] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRemovals
    }

    func setEntry(_ entry: ThumbnailCacheEntry?) throws {
        lock.lock()
        if let entry {
            rows[entry.key.hex] = entry
        } else if let key = entry?.key {
            rows.removeValue(forKey: key.hex)
        }
        lock.unlock()
    }

    func clearRow(_ key: ThumbnailKey) {
        lock.lock()
        rows.removeValue(forKey: key.hex)
        lock.unlock()
    }

    func contains(_ key: ThumbnailKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return rows[key.hex] != nil
    }
}

private final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private func budget(high: Int64, low: Int64) throws -> ThumbnailCacheBudget {
    try ThumbnailCacheBudget(highWaterBytes: high, lowWaterBytes: low)
}

@Test func invalidThumbnailRequestIsRejected() throws {
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 0,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            volumeID: 0,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: -1,
            modifiedAt: 1,
            editVersion: 0
        )
    }
}

@Test func fileHitWithoutIndexRowRebuildsIndexRow() async throws {
    let clock = TestClock(42)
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
    let clock = TestClock(10)
    let counter = TestCounter()
    let generator = TestGenerator { _, _, _ in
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
    let clock = TestClock(10)
    let generator = TestGenerator { _, _, _ in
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

@Test func cacheHitSkipsGenerationAndBatchesAccessUpdates() async throws {
    let clock = TestClock(100)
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
    let clock = TestClock(10)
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
    let gate = TestGate()
    let generator = TestGenerator { _, _, _ in
        await gate.wait()
        try Task.checkCancellation()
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
    gate.open()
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

@Test func bundleEvictsLeastRecentlyUsedEntriesDownToLowWater() async throws {
    let clock = TestClock(1_000)
    let generator = TestGenerator { path, _, _ in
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

@Test func unsupportedKindAndInvalidGeneratorDataFailWithoutCaching() async throws {
    let clock = TestClock(10)
    let generator = TestGenerator { path, _, _ in
        if path.hasSuffix("bad.jpg") {
            return Data([0x01, 0x02, 0x03, 0x04])
        }
        return jpeg(tag: 1)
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
    let unsupported = try request(itemID: 1, path: "raw.cr2", kind: .unsupported)
    do {
        _ = try await service.requestThumbnail(for: unsupported)
        Issue.record("expected unsupported")
    } catch let error as ImageDecodingError {
        #expect(error == .unsupported)
    }
    #expect(generator.calls().isEmpty)
    #expect(index.upserts().isEmpty)

    let bad = try request(itemID: 2, path: "bad.jpg")
    do {
        _ = try await service.requestThumbnail(for: bad)
        Issue.record("expected invalidThumbnailData")
    } catch let error as ThumbnailServiceError {
        #expect(error == .invalidThumbnailData)
    }
    #expect(generator.calls().count == 1)
    #expect(index.upserts().isEmpty)
    #expect(!store.contains(try key(for: bad)))
}

@Test func missingFileWithIndexRowRegeneratesAndHealsCache() async throws {
    let clock = TestClock(10)
    let generator = TestGenerator { _, _, _ in jpeg(tag: 5) }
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
