import Foundation
import os
import ChidoriDomain

/// Writes to the system log, readable in Console.app. Never log paths or file
/// names here; a thumbnail key is a hash and is safe.
private let logger = Logger(subsystem: "photo.chidori", category: "thumbnails")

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
    private let fileSystem: (any FileSystem)?
    private let fileStore: any ThumbnailFileStore
    private let cacheIndex: any ThumbnailCacheIndex
    private let clock: any CatalogClock
    private var budget: ThumbnailCacheBudget
    private let spec: ThumbnailSpec
    private let reader: NASReader
    private let maxConcurrentGenerations: Int
    private let accessBatchSize: Int
    /// How many batches of access times are kept while saving them fails.
    private static let maxPendingAccessBatches = 8

    /// Maximum number of thumbnail generations allowed in flight.
    public var currentConcurrencyLimit: Int {
        maxConcurrentGenerations
    }

    /// How many jobs wait for a free place. Only tests need this and the next one, to
    /// start a request once the one before has arrived.
    var queuedJobCount: Int { waitingQueue.count }

    /// How many requests wait for a job, queued or not.
    var waitingRequestCount: Int { jobs.values.reduce(0) { $0 + $1.waiters.count } }

    private var nextJobID = 0
    private var nextWaiterID = 0
    private var jobs: [Int: Job] = [:]
    private var jobIDByKey: [ThumbnailKey: Int] = [:]
    private var waitingQueue: [Int] = []
    private var activeGenerations = 0
    private var pendingAccessKeys: [ThumbnailKey] = []
    private var pendingAccessSet: Set<ThumbnailKey> = []
    private var accessesSinceFlush = 0
    /// Cleanup that goes on after the limit was lowered, or the emptying of the cache; nil
    /// when neither runs. Its error matters only to the caller of `emptyCache`.
    private var cleanupTask: Task<Void, any Error>?
    /// Whether `cleanupTask` removes everything, whatever the limit is.
    private var isEmptying = false

    /// Makes the reader for thumbnails, which nothing else should share.
    ///
    /// Eight thumbnails are generated at once. A canceled one gives its place back
    /// immediately, but its thread stays blocked until macOS ends the read. Eight
    /// spare threads let new thumbnails load meanwhile. There are no more, because
    /// fast scrolling also leaves canceled reads behind while the NAS is fine, and
    /// 16 reads at once were the fastest (docs/benchmarks/index-reads.md).
    public static func makeReader(timeLimit: DispatchTimeInterval = .seconds(60)) -> NASReader {
        NASReader(maxReads: 8, maxThreads: 16, timeLimit: timeLimit)
    }

    /// - Parameter fileSystem: Tells whether a file is still the one that the catalog knows.
    ///   Without it, as in previews, that isn't checked.
    public init(
        generator: any ThumbnailGenerator,
        fileSystem: (any FileSystem)? = nil,
        fileStore: any ThumbnailFileStore,
        cacheIndex: any ThumbnailCacheIndex,
        clock: any CatalogClock,
        budget: ThumbnailCacheBudget,
        spec: ThumbnailSpec = .current,
        reader: NASReader = ThumbnailService.makeReader(),
        userWaits: UserWaits? = nil,
        maxConcurrentGenerations: Int? = nil,
        accessBatchSize: Int = 32
    ) {
        self.generator = generator
        self.fileSystem = fileSystem
        self.fileStore = fileStore
        self.cacheIndex = cacheIndex
        self.clock = clock
        self.budget = budget
        self.spec = spec
        self.reader = reader
        self.maxConcurrentGenerations = maxConcurrentGenerations ?? reader.maxReads
        self.accessBatchSize = max(1, accessBatchSize)
    }

    /// Current cache eviction budget.
    public var currentBudget: ThumbnailCacheBudget {
        budget
    }

    /// Replaces the cache budget and starts removing the least recently used
    /// thumbnails if the cache is over the new high-water mark.
    ///
    /// Only the first batch is removed before this returns; the rest follow in
    /// the background. If the first batch fails, the old budget stays. While the
    /// cache is emptied, that goes on and makes the most room anyway.
    public func updateBudget(_ newBudget: ThumbnailCacheBudget) throws {
        guard !isEmptying else {
            budget = newBudget
            return
        }
        let needsMore = try removeOldestBatch(under: newBudget)
        budget = newBudget
        cleanupTask?.cancel()
        cleanupTask = needsMore
            ? Task(priority: .utility) { await self.removeOldestBatches() }
            : nil
    }

    /// The space that all cached thumbnails use. The index keeps this number, so nothing is
    /// counted.
    public func usedBytes() throws -> Int64 {
        try cacheIndex.totalBytes()
    }

    /// Whether thumbnails are being removed in the background.
    public var isRemovingThumbnails: Bool { cleanupTask != nil }

    /// Returns once no thumbnails are being removed in the background anymore.
    public func waitUntilThumbnailsAreRemoved() async {
        // Another limit replaces a cleanup, so there may be a new one afterwards.
        while let cleanupTask {
            _ = await cleanupTask.result
        }
    }

    /// Removes all thumbnails and returns when that is done. Requests run meanwhile, and what
    /// they add is removed too, unless it comes after the last batch.
    ///
    /// If this throws or the app quits, the thumbnails that are left still work and count.
    public func emptyCache() async throws {
        if !isEmptying {
            cleanupTask?.cancel()
            isEmptying = true
            cleanupTask = Task(priority: .utility) { try await self.removeAllBatches() }
        }
        try await cleanupTask?.value
    }

    /// Returns the thumbnail from the cache, or nil if it has to be made with
    /// `requestThumbnail`. Never waits for the NAS or for other thumbnails.
    ///
    /// For a missing photo, only a thumbnail that is surely its own counts, so its file was checked
    /// after it was made. Another photo may be
    /// in its place, and that one's thumbnail stays as it is.
    public func cachedThumbnail(for item: MediaItem) throws -> ThumbnailResult? {
        // While this waited for the actor, the photo may have scrolled away.
        try Task.checkCancellation()
        let editVersion = ThumbnailRequestBuilder.editVersion
        let key = try ThumbnailKey.make(
            spec: spec,
            volumeID: item.volumeID,
            path: item.path,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            editVersion: editVersion
        )
        return try cachedResult(
            for: key, itemID: item.id, editVersion: editVersion, isMissing: item.isMissing)
    }

    public func requestThumbnail(
        for request: ThumbnailRequest,
        priority: CurrentThumbnailPriority
    ) async throws -> ThumbnailResult {
        try await requestThumbnail(for: request, priority: priority.value)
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

        // It may have been made since the caller looked, while the caller waited for the NAS.
        if let hit = try cachedResult(
            for: key, itemID: request.itemID, editVersion: request.editVersion
        ) {
            return hit
        }

        let waiterID = nextWaiterID
        nextWaiterID += 1
        let jobID: Int
        // One for another item may show the photo that was in this place before.
        if let existingID = jobIDByKey[key], var existing = jobs[existingID],
           existing.request.itemID == request.itemID {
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
                    spec: spec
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

    /// Removes a thumbnail that can't be decoded, so that the next request makes it again
    /// (domain invariant D18). `ThumbnailFileStore` finds only files that are cut off.
    ///
    /// Another request may have found the same damage and replaced the file already. That
    /// new one stays. Nothing can come between looking and removing, because there is no
    /// `await`.
    func discardDamagedThumbnail(_ damaged: ThumbnailResult) {
        logFailure(of: "removing a damaged thumbnail") {
            guard try fileStore.readThumbnail(for: damaged.key) == damaged.data else {
                return
            }
            try cacheIndex.remove(keys: [damaged.key]) { try fileStore.removeThumbnail(for: $0) }
        }
    }

    /// Removes the thumbnail of an item from the cache, because the item is about to stand for
    /// another photo with the same path, size and time (`CatalogIndexer`, issue #513). If that
    /// fails, the thumbnail stays wrong until its place in the cache is needed.
    public func forgetThumbnail(of item: MediaItem) {
        logFailure(of: "removing the thumbnail of another photo") {
            let key = try ThumbnailKey.make(
                spec: spec,
                volumeID: item.volumeID,
                path: item.path,
                fileSize: item.fileSize,
                modifiedAt: item.modifiedAt,
                editVersion: ThumbnailRequestBuilder.editVersion
            )
            try cacheIndex.remove(keys: [key]) { try fileStore.removeThumbnail(for: $0) }
            forgetAccess(to: key)
        }
    }

    /// Writes pending access-time updates to the cache index in one batch.
    public func flushAccessUpdates() throws {
        try flushPendingAccess(at: max(0, clock.nowMilliseconds()))
    }

    /// Returns the cached thumbnail of an item.
    ///
    /// Two photos with the same size and modification time that change places also change
    /// cache keys (`KnownFile.owner`, issue #513). Each photo is an item of its own, so a
    /// thumbnail made for another item is removed, and the caller makes a new one. That
    /// also happens once to a photo that was seen in its new place before chidori
    /// recognized it, because its new item is gone since.
    private func cachedResult(
        for key: ThumbnailKey,
        itemID: Int64,
        editVersion: Int64,
        isMissing: Bool = false
    ) throws -> ThumbnailResult? {
        guard let data = try fileStore.readThumbnail(for: key) else {
            // A file that vanished or was corrupt leaves a stale index row;
            // remove it so the cache size doesn't count bytes that no longer
            // exist on disk.
            logFailure(of: "removing a stale cache entry") {
                if try cacheIndex.entry(for: key) != nil {
                    try cacheIndex.remove(keys: [key])
                }
            }
            forgetAccess(to: key)
            return nil
        }
        var entry: ThumbnailCacheEntry?
        // Without the index nobody knows whose thumbnail it is. It is nearly always right.
        logFailure(of: "reading the cache index") {
            entry = try cacheIndex.entry(for: key)
        }
        if isMissing, entry?.itemID != itemID || entry?.isChecked != true {
            // Of the photo that is there now, or nobody knows of which. One that wasn't checked can
            // show a photo that took the file's name before the last check of the folder.
            return nil
        }
        if let entry, entry.itemID != itemID {
            logFailure(of: "removing the thumbnail of another photo") {
                try cacheIndex.remove(keys: [key]) { try fileStore.removeThumbnail(for: $0) }
            }
            forgetAccess(to: key)
            return nil
        }
        logFailure(of: "updating the cache index") {
            if entry == nil {
                // A disposable index can be cleared while files survive; rebuild
                // the missing row so LRU accounting still sees this file. Nobody knows
                // whether it was checked, so it counts as unchecked.
                let entry = try ThumbnailCacheEntry(
                    key: key,
                    itemID: itemID,
                    spec: spec,
                    editVersion: editVersion,
                    fileSize: Int64(data.count),
                    lastAccess: max(0, clock.nowMilliseconds())
                )
                try cacheIndex.upsert(entry)
                try makeRoom()
            } else {
                recordAccess(key)
            }
        }
        return ThumbnailResult(data: data, key: key, cacheHit: true)
    }

    private func forgetAccess(to key: ThumbnailKey) {
        pendingAccessKeys.removeAll { $0 == key }
        pendingAccessSet.remove(key)
    }

    /// Runs cache upkeep that must not hide a thumbnail: a failure is logged,
    /// and a later request tries again.
    private func logFailure(of action: String, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            logger.error("Failed \(action, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// Notes that a cached thumbnail was shown. Access times are saved in
    /// batches; after a failure the most recent ones are kept and tried again
    /// with the next batch.
    private func recordAccess(_ key: ThumbnailKey) {
        guard pendingAccessSet.insert(key).inserted else {
            return
        }
        pendingAccessKeys.append(key)
        if pendingAccessKeys.count > accessBatchSize * Self.maxPendingAccessBatches {
            pendingAccessSet.remove(pendingAccessKeys.removeFirst())
        }
        accessesSinceFlush += 1
        if accessesSinceFlush >= accessBatchSize {
            logFailure(of: "saving access times") {
                try flushPendingAccess(at: max(0, clock.nowMilliseconds()))
            }
        }
    }

    private func flushPendingAccess(at timestamp: Int64) throws {
        guard !pendingAccessKeys.isEmpty else {
            return
        }
        // Reset before trying, so a failure waits for another full batch.
        accessesSinceFlush = 0
        try cacheIndex.touch(keys: pendingAccessKeys, at: timestamp)
        pendingAccessKeys.removeAll(keepingCapacity: true)
        pendingAccessSet.removeAll(keepingCapacity: true)
    }

    private func acquireSlot(jobID: Int) async throws {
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
            // Not the priority the job started with: a visible request may have
            // joined it since.
            insertWaiting(jobID, priority: job.priority)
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
        spec: ThumbnailSpec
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

        try await acquireSlot(jobID: jobID)
        acquiredSlot = true
        try Task.checkCancellation()

        let (data, isOfItem) = try await generate(request, key: key, spec: spec)
        try Task.checkCancellation()
        guard Self.isCompleteJPEG(data) else {
            throw ThumbnailServiceError.invalidThumbnailData
        }

        if isOfItem {
            cache(data, for: request, key: key, spec: spec)
        }
        return ThumbnailResult(data: data, key: key, cacheHit: false)
    }

    /// Generates a thumbnail on a thread of its own. When the request is canceled
    /// or takes too long, this ends at once, even if the thread stays blocked by a
    /// stalled NAS (decision 0016).
    ///
    /// Another photo may have taken the file's name since the last check of the folder. Its
    /// thumbnail is shown until the next check, as the file is what the user would open. But it
    /// isn't kept, or the item would still show that photo once it is missing itself.
    ///
    /// - Returns: The thumbnail, and whether the file is the one that the catalog knows.
    private func generate(
        _ request: ThumbnailRequest, key: ThumbnailKey, spec: ThumbnailSpec
    ) async throws -> (data: Data, isOfItem: Bool) {
        let cancellation = ReadCancellation()
        do {
            return try await reader.read { [generator, fileSystem] in
                let data = try generator.thumbnailJPEG(
                    atPath: request.absolutePath,
                    kind: request.kind,
                    spec: spec,
                    cancellation: cancellation
                )
                // Afterwards, so that a file replaced while it was read is noticed too.
                return (data, Self.isUnchanged(request, key: key, in: fileSystem))
            }
        } catch {
            cancellation.cancel()
            throw error
        }
    }

    /// Whether the file still has the size and time that the catalog knows. Without an answer from
    /// the NAS, nobody knows, so the photo is read again the next time it is shown.
    private static func isUnchanged(
        _ request: ThumbnailRequest, key: ThumbnailKey, in fileSystem: (any FileSystem)?
    ) -> Bool {
        guard let fileSystem else {
            return true
        }
        do {
            guard let file = try fileSystem.entry(atPath: request.absolutePath),
                  let modifiedAt = file.modifiedAt else {
                return false
            }
            return file.fileSize == request.fileSize && KnownFile.isSameTime(modifiedAt, request.modifiedAt)
        } catch {
            // An error of another kind could contain the path.
            let reason = (error as? FileSystemError).map { "\($0)" } ?? "unknown error"
            logger.error("""
                Didn't keep thumbnail \(key.hex, privacy: .public), because looking up its file failed: \
                \(reason, privacy: .public)
                """)
            return false
        }
    }

    /// Saves a new thumbnail and makes room for it. The thumbnail is good even
    /// if the cache can't keep it, so failures are only logged.
    private func cache(
        _ data: Data,
        for request: ThumbnailRequest,
        key: ThumbnailKey,
        spec: ThumbnailSpec
    ) {
        do {
            try fileStore.writeThumbnail(data, for: key)
            try cacheIndex.upsert(
                try ThumbnailCacheEntry(
                    key: key,
                    itemID: request.itemID,
                    spec: spec,
                    editVersion: request.editVersion,
                    fileSize: Int64(data.count),
                    lastAccess: max(0, clock.nowMilliseconds()),
                    isChecked: fileSystem != nil
                )
            )
        } catch {
            logger.error("Failed caching a thumbnail: \(error, privacy: .public)")
            // A file without an index row isn't counted toward the limit.
            logFailure(of: "removing an uncounted thumbnail") {
                try fileStore.removeThumbnail(for: key)
            }
            return
        }
        logFailure(of: "cleaning up the cache") {
            try makeRoom()
        }
    }

    /// Removes one batch if a new entry put the cache over its limit. While the
    /// background cleanup runs, it is left to that, so requests don't also wait
    /// for each other's batches.
    private func makeRoom() throws {
        guard cleanupTask == nil else {
            return
        }
        try removeOldestBatch(under: budget)
    }

    /// Removes one batch of the least recently used thumbnails if the cache is
    /// over its limit, and returns whether it is still above the low-water mark.
    ///
    /// There is no `await` in here. An actor runs other calls only while one of
    /// its functions is suspended at an `await`, so no request for the same key
    /// can run between deleting a file and deleting its index row.
    @discardableResult
    private func removeOldestBatch(
        under budget: ThumbnailCacheBudget,
        alreadyCleaning: Bool = false
    ) throws -> Bool {
        // Ask the index every time: another copy of the app may share it.
        guard budget.needsCleanup(
            totalBytes: try cacheIndex.totalBytes(),
            alreadyCleaning: alreadyCleaning
        ) else {
            return false
        }
        // Save recent accesses first, so thumbnails just shown aren't the oldest.
        logFailure(of: "saving access times") {
            try flushPendingAccess(at: max(0, clock.nowMilliseconds()))
        }
        let oldestEntries = try cacheIndex.oldestEntries(limit: ThumbnailCacheEviction.batchSize)
        let batch = ThumbnailCacheEviction.nextBatch(
            oldestEntries: oldestEntries,
            // Read again: `oldestEntries` drops unreadable rows from the total.
            totalBytes: try cacheIndex.totalBytes(),
            budget: budget
        )
        guard !batch.isEmpty else {
            return false
        }
        try cacheIndex.remove(keys: batch) { key in
            // Drop the row even if its file can't be deleted. Otherwise every
            // cleanup would try the same file again and remove nothing else.
            logFailure(of: "deleting cached file \(key.hex)") {
                try fileStore.removeThumbnail(for: key)
            }
        }
        return budget.needsCleanup(totalBytes: try cacheIndex.totalBytes(), alreadyCleaning: true)
    }

    /// Removes batches down to the low-water mark. `Task.yield()` between them
    /// lets waiting thumbnail requests run first.
    ///
    /// Only `updateBudget` and `emptyCache` cancel a run, and they replace
    /// `cleanupTask` in the same step. So a cancelled run must leave `cleanupTask`
    /// alone: it may already belong to a newer run. Any other run clears it when it
    /// ends, with no `await` since the check that it isn't cancelled.
    private func removeOldestBatches() async {
        while !Task.isCancelled {
            var needsMore = false
            // A failure ends the run; the next new thumbnail cleans up again.
            logFailure(of: "cleaning up the cache") {
                needsMore = try removeOldestBatch(under: budget, alreadyCleaning: true)
            }
            guard needsMore else {
                cleanupTask = nil
                return
            }
            await Task.yield()
        }
    }

    /// Removes everything in the same small batches. Nothing cancels this run.
    ///
    /// A file that can't be deleted ends it, unlike in a cleanup. Otherwise a folder that
    /// chidori may not write to would lose all its entries here, and its files would take up
    /// space that nobody counts. The entries of the files deleted before it are gone.
    private func removeAllBatches() async throws {
        defer {
            isEmptying = false
            cleanupTask = nil
        }
        while true {
            let batch = try cacheIndex.oldestEntries(limit: ThumbnailCacheEviction.batchSize)
            guard !batch.isEmpty else {
                return
            }
            try cacheIndex.remove(keys: batch.map(\.key)) { try fileStore.removeThumbnail(for: $0) }
            await Task.yield()
        }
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
