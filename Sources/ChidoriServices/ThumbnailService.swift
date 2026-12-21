import Foundation
import ChidoriDomain

/// Scheduling priority for thumbnail generation. Visible cells go before
/// prefetched cells when the bounded generation pool is full.
public enum ThumbnailPriority: Int, Sendable, Comparable {
    case prefetch = 0
    case visible = 1

    public static func < (lhs: ThumbnailPriority, rhs: ThumbnailPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Typed failures produced by thumbnail service validation.
public enum ThumbnailServiceError: Error, Equatable, Sendable {
    /// The request has an invalid item ID, path, volume, size or edit version.
    case invalidRequest
    /// The generator returned bytes that are not a complete JPEG.
    case invalidThumbnailData
    /// The item's volume is not currently mounted.
    case volumeUnavailable
}

/// Everything the thumbnail service needs to derive a cache key and generate one thumbnail.
public struct ThumbnailRequest: Hashable, Sendable {
    public let itemID: Int64
    public let kind: MediaKind
    public let absolutePath: String
    public let volumeID: Int64
    public let relativePath: RelativePath
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let editVersion: Int64

    public init(
        itemID: Int64,
        kind: MediaKind,
        absolutePath: String,
        volumeID: Int64,
        relativePath: RelativePath,
        fileSize: Int64,
        modifiedAt: Int64,
        editVersion: Int64
    ) throws {
        guard itemID > 0,
              !absolutePath.isEmpty,
              volumeID > 0,
              fileSize >= 0,
              editVersion >= 0 else {
            throw ThumbnailServiceError.invalidRequest
        }
        self.itemID = itemID
        self.kind = kind
        self.absolutePath = absolutePath
        self.volumeID = volumeID
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.editVersion = editVersion
    }
}

/// Result of a thumbnail request, including whether the bytes came from cache.
public struct ThumbnailResult: Equatable, Sendable {
    public let data: Data
    public let key: ThumbnailKey
    public let cacheHit: Bool

    public init(data: Data, key: ThumbnailKey, cacheHit: Bool) {
        self.data = data
        self.key = key
        self.cacheHit = cacheHit
    }
}

/// Coordinates on-demand thumbnail generation, caching, access tracking and eviction.
///
/// The actor serializes scheduling, in-flight sharing, cache index writes and
/// eviction decisions. Generation itself awaits the injected generator outside
/// the actor, bounded by `maxConcurrentGenerations`; visible requests are
/// queued before prefetched ones, identical in-flight keys share one job, and
/// cancelling the last waiter cancels queued or active work.
public actor ThumbnailService {
    private struct Job {
        let id: Int
        let key: ThumbnailKey
        let request: ThumbnailRequest
        var priority: ThumbnailPriority
        var task: Task<ThumbnailResult, Error>?
        var waiters: Set<Int>
        var slotContinuation: CheckedContinuation<Void, Error>?
    }

    private let generator: any ThumbnailGenerator
    private let fileStore: any ThumbnailFileStore
    private let cacheIndex: any ThumbnailCacheIndex
    private let clock: any CatalogClock
    private let budget: ThumbnailCacheBudget
    private let spec: ThumbnailSpec
    private let maxConcurrentGenerations: Int
    private let accessBatchSize: Int

    private var nextJobID = 0
    private var nextWaiterID = 0
    private var jobs: [Int: Job] = [:]
    private var jobIDByKey: [ThumbnailKey: Int] = [:]
    private var waitingQueue: [Int] = []
    private var activeGenerations = 0
    private var pendingAccessKeys: [ThumbnailKey] = []
    private var pendingAccessSet: Set<ThumbnailKey> = []

    public init(
        generator: any ThumbnailGenerator,
        fileStore: any ThumbnailFileStore,
        cacheIndex: any ThumbnailCacheIndex,
        clock: any CatalogClock,
        budget: ThumbnailCacheBudget,
        spec: ThumbnailSpec = .current,
        maxConcurrentGenerations: Int = 4,
        accessBatchSize: Int = 32
    ) {
        self.generator = generator
        self.fileStore = fileStore
        self.cacheIndex = cacheIndex
        self.clock = clock
        self.budget = budget
        self.spec = spec
        self.maxConcurrentGenerations = max(1, maxConcurrentGenerations)
        self.accessBatchSize = max(1, accessBatchSize)
    }

    /// Returns cached thumbnail bytes or generates the missing thumbnail.
    ///
    /// The first request for a key runs the generator once; simultaneous
    /// requests for the same key wait on that shared job. Cancelling a request
    /// removes its waiter and cancels the job when no waiter remains.
    public func requestThumbnail(
        for request: ThumbnailRequest,
        priority: ThumbnailPriority = .visible
    ) async throws -> ThumbnailResult {
        try Task.checkCancellation()
        if request.kind == .unsupported {
            throw ImageDecodingError.unsupported
        }
        let key = try ThumbnailKey.make(
            spec: spec,
            volumeID: request.volumeID,
            path: request.relativePath,
            fileSize: request.fileSize,
            modifiedAt: request.modifiedAt,
            editVersion: request.editVersion
        )

        if let hit = try cachedResult(for: request, key: key) {
            return hit
        }

        let waiterID = nextWaiterID
        nextWaiterID += 1
        let jobID: Int
        if let existingID = jobIDByKey[key], var existing = jobs[existingID] {
            existing.waiters.insert(waiterID)
            if priority > existing.priority {
                existing.priority = priority
                if existing.slotContinuation != nil,
                   let queueIndex = waitingQueue.firstIndex(of: existingID) {
                    waitingQueue.remove(at: queueIndex)
                    jobs[existingID] = existing
                    insertWaiting(existingID, priority: priority)
                } else {
                    jobs[existingID] = existing
                }
            } else {
                jobs[existingID] = existing
            }
            jobID = existingID
        } else {
            jobID = nextJobID
            nextJobID += 1
            var job = Job(
                id: jobID,
                key: key,
                request: request,
                priority: priority,
                task: nil,
                waiters: [waiterID],
                slotContinuation: nil
            )
            let spec = self.spec
            job.task = Task<ThumbnailResult, Error> {
                try await self.runJob(
                    jobID: jobID,
                    key: key,
                    request: request,
                    spec: spec,
                    priority: priority
                )
            }
            jobs[jobID] = job
            jobIDByKey[key] = jobID
        }

        guard let task = jobs[jobID]?.task else {
            throw CancellationError()
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                Task { await self.cancelWaiter(jobID: jobID, waiterID: waiterID) }
            }
            try Task.checkCancellation()
            detachWaiter(jobID: jobID, waiterID: waiterID)
            return ThumbnailResult(data: result.data, key: result.key, cacheHit: false)
        } catch {
            detachWaiter(jobID: jobID, waiterID: waiterID)
            throw error
        }
    }

    /// Writes pending access-time updates to the cache index in one batch.
    public func flushAccessUpdates() throws {
        try flushPendingAccess(at: max(0, clock.nowMilliseconds()))
    }

    private func cachedResult(
        for request: ThumbnailRequest,
        key: ThumbnailKey
    ) throws -> ThumbnailResult? {
        guard let data = try fileStore.readThumbnail(for: key) else {
            // A file that vanished or was corrupt leaves a stale index row;
            // remove it so eviction planning does not count bytes that no
            // longer exist on disk.
            if try cacheIndex.entry(for: key) != nil {
                try cacheIndex.remove(keys: [key])
            }
            pendingAccessKeys.removeAll { $0 == key }
            pendingAccessSet.remove(key)
            return nil
        }
        let now = max(0, clock.nowMilliseconds())
        if try cacheIndex.entry(for: key) == nil {
            // A disposable index can be cleared while files survive; rebuild
            // the missing row so LRU accounting still sees this file.
            let entry = try ThumbnailCacheEntry(
                key: key,
                itemID: request.itemID,
                spec: spec,
                editVersion: request.editVersion,
                fileSize: Int64(data.count),
                lastAccess: now
            )
            try cacheIndex.upsert(entry)
            try evictIfNeeded()
        } else {
            try recordAccess(key, at: now)
        }
        return ThumbnailResult(data: data, key: key, cacheHit: true)
    }

    private func recordAccess(_ key: ThumbnailKey, at timestamp: Int64) throws {
        if pendingAccessSet.insert(key).inserted {
            pendingAccessKeys.append(key)
        }
        if pendingAccessKeys.count >= accessBatchSize {
            try flushPendingAccess(at: timestamp)
        }
    }

    private func flushPendingAccess(at timestamp: Int64) throws {
        guard !pendingAccessKeys.isEmpty else {
            return
        }
        let keys = pendingAccessKeys
        try cacheIndex.touch(keys: keys, at: timestamp)
        pendingAccessKeys.removeAll(keepingCapacity: true)
        pendingAccessSet.removeAll(keepingCapacity: true)
    }

    private func acquireSlot(
        jobID: Int,
        priority: ThumbnailPriority
    ) async throws {
        try Task.checkCancellation()
        if activeGenerations < maxConcurrentGenerations {
            activeGenerations += 1
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guard var job = jobs[jobID] else {
                continuation.resume(throwing: CancellationError())
                return
            }
            job.slotContinuation = continuation
            jobs[jobID] = job
            insertWaiting(jobID, priority: priority)
        }
    }

    private func insertWaiting(_ jobID: Int, priority: ThumbnailPriority) {
        if priority == .visible,
           let firstPrefetch = waitingQueue.firstIndex(where: {
               jobs[$0]?.priority == .prefetch
           }) {
            waitingQueue.insert(jobID, at: firstPrefetch)
        } else {
            waitingQueue.append(jobID)
        }
    }

    private func releaseSlot() {
        activeGenerations = max(0, activeGenerations - 1)
        while activeGenerations < maxConcurrentGenerations, !waitingQueue.isEmpty {
            let nextID = waitingQueue.removeFirst()
            guard var job = jobs[nextID], let continuation = job.slotContinuation else {
                continue
            }
            job.slotContinuation = nil
            jobs[nextID] = job
            activeGenerations += 1
            continuation.resume()
        }
    }

    private func runJob(
        jobID: Int,
        key: ThumbnailKey,
        request: ThumbnailRequest,
        spec: ThumbnailSpec,
        priority: ThumbnailPriority
    ) async throws -> ThumbnailResult {
        var acquiredSlot = false
        defer {
            if acquiredSlot {
                releaseSlot()
            }
            // Remove the job only if it is still the one registered for this
            // key; a cancelled waiter may already have replaced it.
            if let existing = jobs[jobID], existing.key == key {
                jobs.removeValue(forKey: jobID)
                if jobIDByKey[key] == jobID {
                    jobIDByKey.removeValue(forKey: key)
                }
            }
        }

        try await acquireSlot(jobID: jobID, priority: priority)
        acquiredSlot = true
        try Task.checkCancellation()

        let data = try await generator.thumbnailJPEG(
            atPath: request.absolutePath,
            kind: request.kind,
            spec: spec
        )
        try Task.checkCancellation()
        guard Self.isCompleteJPEG(data) else {
            throw ThumbnailServiceError.invalidThumbnailData
        }

        let now = max(0, clock.nowMilliseconds())
        try fileStore.writeThumbnail(data, for: key)
        let entry = try ThumbnailCacheEntry(
            key: key,
            itemID: request.itemID,
            spec: spec,
            editVersion: request.editVersion,
            fileSize: Int64(data.count),
            lastAccess: now
        )
        try cacheIndex.upsert(entry)
        try evictIfNeeded()
        return ThumbnailResult(data: data, key: key, cacheHit: false)
    }

    private func evictIfNeeded() throws {
        try flushPendingAccess(at: max(0, clock.nowMilliseconds()))
        let entries = try cacheIndex.entries()
        let plan = try ThumbnailCacheEviction.evictionPlan(entries: entries, budget: budget)
        guard !plan.isEmpty else {
            return
        }
        for key in plan {
            try fileStore.removeThumbnail(for: key)
        }
        try cacheIndex.remove(keys: plan)
    }

    private func cancelWaiter(jobID: Int, waiterID: Int) {
        guard var job = jobs[jobID], job.waiters.remove(waiterID) != nil else {
            return
        }
        guard job.waiters.isEmpty else {
            jobs[jobID] = job
            return
        }
        removeJob(job)
    }

    private func detachWaiter(jobID: Int, waiterID: Int) {
        guard var job = jobs[jobID], job.waiters.remove(waiterID) != nil else {
            return
        }
        if job.waiters.isEmpty {
            // A normal completion normally finds the job already removed by
            // runJob's defer; this handles a failure path that leaves it.
            if job.slotContinuation != nil {
                removeJob(job)
            } else {
                jobs[jobID] = job
            }
        } else {
            jobs[jobID] = job
        }
    }

    private func removeJob(_ job: Job) {
        jobs.removeValue(forKey: job.id)
        if jobIDByKey[job.key] == job.id {
            jobIDByKey.removeValue(forKey: job.key)
        }
        waitingQueue.removeAll { $0 == job.id }
        if let continuation = job.slotContinuation {
            continuation.resume(throwing: CancellationError())
        }
        job.task?.cancel()
    }

    private static func isCompleteJPEG(_ data: Data) -> Bool {
        guard data.count >= 4, data.count <= LocalThumbnailLimit.maxBytes else {
            return false
        }
        let start = data.startIndex
        let end = data.endIndex
        return data[start] == 0xFF
            && data[start + 1] == 0xD8
            && data[start + 2] == 0xFF
            && data[end - 2] == 0xFF
            && data[end - 1] == 0xD9
    }

    private enum LocalThumbnailLimit {
        static let maxBytes = 8 * 1024 * 1024
    }
}
