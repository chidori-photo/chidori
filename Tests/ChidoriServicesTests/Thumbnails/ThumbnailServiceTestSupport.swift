import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence


func request(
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

func jpeg(tag: UInt8) -> Data {
    Data([0xFF, 0xD8, 0xFF, 0xE0, tag, 0x01, 0x02, 0xFF, 0xD9])
}

func key(for request: ThumbnailRequest, spec: ThumbnailSpec = .current) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: spec,
        volumeID: request.volumeID,
        path: request.relativePath,
        fileSize: request.fileSize,
        modifiedAt: request.modifiedAt,
        editVersion: request.editVersion
    )
}

final class TestClock: CatalogClock, @unchecked Sendable {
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

final class TestGenerator: ThumbnailGenerator, @unchecked Sendable {
    /// Gets the path. May block its thread, as reads from the NAS do.
    typealias Operation = @Sendable (String, ReadCancellation) throws -> Data

    private let lock = NSLock()
    private let operation: Operation
    private var recordedCalls: [String] = []
    private var activeCount = 0
    private var highestActive = 0
    private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(
        operation: @escaping Operation = { _, _ in jpeg(tag: 1) }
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
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        let waiters = beginCall(path: path)
        for waiter in waiters {
            waiter.resume()
        }
        defer { endCall() }
        return try operation(path, cancellation)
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

    func waitUntilStarted(_ path: String) async throws {
        try await waitUntil { self.hasStarted(path) }
    }
}

/// Stands for a read that goes on until it is canceled, and ignores even that: it
/// returns then instead of throwing.
func waitUntilCanceled(_ cancellation: ReadCancellation) {
    let canceled = DispatchSemaphore(value: 0)
    cancellation.onCancel { canceled.signal() }
    // The time only ends a test that already fails.
    if canceled.wait(timeout: .now() + 20) == .timedOut {
        Issue.record("the read was never canceled")
    }
}

/// Blocks reads until the test opens it.
final class TestGate: @unchecked Sendable {
    /// A lock that can also wait until another thread calls `broadcast`.
    private let condition = NSCondition()
    private var isOpen = false

    func wait() {
        let end = Date(timeIntervalSinceNow: 20)
        let opened = condition.withLock {
            while !isOpen, condition.wait(until: end) {}
            return isOpen
        }
        if !opened {
            Issue.record("a gate was never opened")
        }
    }

    func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }
}

final class TestFileStore: ThumbnailFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var undeletableKeys: Set<ThumbnailKey> = []
    private var removedCount = 0
    private var firstRemovalGate: DispatchSemaphore?
    private var isHoldingFirstRemoval = false
    private var removalObserver: (@Sendable (Int) -> Void)?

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
        let gate = firstRemovalGate
        firstRemovalGate = nil
        isHoldingFirstRemoval = gate != nil
        lock.unlock()
        gate?.wait()

        let observe = try {
            lock.lock()
            defer { lock.unlock() }
            guard !undeletableKeys.contains(key) else {
                throw ThumbnailCacheError.storageFailure
            }
            removedCount += 1
            files.removeValue(forKey: key.hex)
            return { [removalObserver, removedCount] in removalObserver?(removedCount) }
        }()
        observe()
    }

    /// Calls `observer` after each removal with the number of removals so far.
    /// It runs on the service actor, in the middle of a batch.
    func onRemoval(_ observer: @escaping @Sendable (Int) -> Void) {
        lock.lock()
        removalObserver = observer
        lock.unlock()
    }

    func makeUndeletable(_ key: ThumbnailKey) {
        lock.lock()
        undeletableKeys.insert(key)
        lock.unlock()
    }

    /// Blocks the next removal until the returned semaphore is signaled, so a
    /// test can act while a cleanup is known to be running.
    func holdNextRemoval() -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        lock.lock()
        firstRemovalGate = gate
        lock.unlock()
        return gate
    }

    var isHoldingRemoval: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isHoldingFirstRemoval
    }

    var removals: Int {
        lock.lock()
        defer { lock.unlock() }
        return removedCount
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

final class TestCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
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

    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = rows.values.sorted {
            ($0.lastAccess, $0.key.hex) < ($1.lastAccess, $1.key.hex)
        }
        return Array(sorted.prefix(limit))
    }

    func totalBytes() throws -> Int64 {
        try oldestEntries(limit: .max).reduce(0) { $0 + $1.fileSize }
    }

    func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        for key in keys {
            try deleteFile(key)
        }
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

/// Marks work done for a thumbnail request. A task-local value is passed on to
/// every `Task` started while it is set, so it also reaches the service's jobs.
enum ThumbnailRequestScope {
    @TaskLocal static var isActive = false
}

/// Wraps the real cache index, records how much each call reads or removes, and
/// fails the operations a test names.
final class ObservedCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    enum Operation: Hashable {
        case entry, upsert, touch, remove
    }

    private let base: any ThumbnailCacheIndex
    private let lock = NSLock()
    private var failing: Set<Operation> = []
    private var recordedReads: [Int] = []
    private var recordedBatches: [Int] = []
    private var recordedTouches: [Int] = []
    private var recordedRequestBatches = 0
    private var recordedFailedRemovals = 0
    private var beforeRead: (@Sendable (any ThumbnailCacheIndex) throws -> Void)?

    init(_ base: any ThumbnailCacheIndex) {
        self.base = base
    }

    /// Makes exactly these operations fail until the next call.
    func fail(_ operations: Operation...) {
        lock.lock()
        failing = Set(operations)
        lock.unlock()
    }

    /// Number of entries returned by each read of the oldest entries.
    var reads: [Int] { locked { recordedReads } }
    /// Number of entries removed together with their files, per batch.
    var batches: [Int] { locked { recordedBatches } }
    /// Number of access times in each attempted update.
    var touches: [Int] { locked { recordedTouches } }
    /// Batches removed inside a thumbnail request, not by the background cleanup.
    var requestBatches: Int { locked { recordedRequestBatches } }
    var failedRemovals: Int { locked { recordedFailedRemovals } }

    /// Runs `action` on the wrapped index before each read of the oldest entries.
    func beforeEachRead(_ action: @escaping @Sendable (any ThumbnailCacheIndex) throws -> Void) {
        locked { beforeRead = action }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func check(_ operation: Operation) throws {
        if locked({ failing.contains(operation) }) {
            throw ThumbnailCacheError.storageFailure
        }
    }

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        try check(.entry)
        return try base.entry(for: key)
    }

    func upsert(_ entry: ThumbnailCacheEntry) throws {
        try check(.upsert)
        try base.upsert(entry)
    }

    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        locked { recordedTouches.append(keys.count) }
        try check(.touch)
        try base.touch(keys: keys, at: timestamp)
    }

    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        try locked { beforeRead }?(base)
        let entries = try base.oldestEntries(limit: limit)
        locked { recordedReads.append(entries.count) }
        return entries
    }

    func totalBytes() throws -> Int64 {
        try base.totalBytes()
    }

    func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        do {
            try check(.remove)
        } catch {
            locked { recordedFailedRemovals += 1 }
            throw error
        }
        try base.remove(keys: keys, deletingFile: deleteFile)
        locked {
            recordedBatches.append(keys.count)
            if ThumbnailRequestScope.isActive {
                recordedRequestBatches += 1
            }
        }
    }
}

/// Polls until `condition` holds; the timeout only ends a run that is already
/// failing.
func waitUntil(_ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while try await !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition was not met in time")
            return
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

func budget(high: Int64, low: Int64) throws -> ThumbnailCacheBudget {
    try ThumbnailCacheBudget(highWaterBytes: high, lowWaterBytes: low)
}
