import ChidoriDomain

/// Runs queued or interrupted catalog index jobs against the mounted volume.
///
/// The actor owns the only indexing loop, so folder listings and catalog writes
/// are serialized. Photo/video metadata reads run concurrently within a folder,
/// because SMB metadata latency is per-file and serial reads would take hours
/// for a large library. Each folder is processed parent-first: its direct child
/// folders are registered as `indexing`, its regular media files are decoded and upserted in bounded
/// batches in deterministic entry order, and then the folder is marked
/// `indexed`. On cancellation or failure the running job is interrupted, and a
/// later call resumes unfinished folders without re-walking already indexed
/// ones.
///
/// Every call that can block on the NAS goes through `reader`. So a stalled NAS
/// never blocks this actor, and a canceled run ends at once, even while its
/// reads are still blocked.
///
/// One bad folder doesn't stop a job (decision 0017). If the volume is still
/// connected, the folder's failure is recorded and the job continues without
/// it and everything inside it. Several such folders in a row interrupt the
/// job anyway, in case the check is wrong. A folder that is gone from the NAS is
/// marked missing instead, and doesn't count as failed. One that only takes too long
/// is tried once more at the end of the job, before it counts as failed.
///
/// An actor runs one piece of code at a time, but only between `await`s: while
/// a run waits for a metadata read, another call can start on the same actor.
/// So each index run and rescan holds a `RunToken`, and only the current one
/// may write to the catalog. A token stops being current when:
/// - its run ends;
/// - an index run begins, even before it can start its job. It takes over from
///   any earlier run or rescan, even one that wasn't canceled and still waits
///   for a read;
/// - its job is abandoned;
/// - a rescan starts. It takes over from an earlier rescan, and from an index
///   run whose job isn't `running` in the catalog. While the job is
///   `running`, the rescan is refused instead, so that checking a folder for
///   changes never stops indexing.
///
/// Following up on a folder that was expanded in the tree
/// (`updateKnownSubfolders`) takes a token only if no other is current, so it
/// never ends other work. Reading the fingerprints of photos that just got a
/// label or keyword (`readFingerprints`) takes none at all.
///
/// A run that lost its token writes nothing more and throws
/// `CancellationError`, whatever its last read returned.
public actor CatalogIndexer {
    /// Identifies one index run or rescan. The job ID can't do that, because
    /// resuming a paused job runs it again under the same ID.
    struct RunToken: Equatable {
        enum Kind {
            case indexJob
            case rescan
        }

        let number: UInt64
        let kind: Kind
    }

    struct FolderIndexResult {
        let mediaCount: Int
        let discoveredFolders: [Folder]
        /// The subfolders that are gone, and all folders inside them.
        let missingFolderIDs: Set<Int64>
    }

    /// So many folders failing in a row interrupt the job.
    static let maxFailuresInARow = 5

    /// One folder or file of a listing, with the name to use for it.
    struct ListedEntry: Sendable {
        let entry: FileEntry
        let path: RelativePath
        /// The second of two names that differ only by case or Unicode form.
        let otherName: String?
    }

    /// A listed file whose size and modification time are known.
    struct ListedFile: Sendable {
        let path: RelativePath
        /// The second of two names that differ only by case or Unicode form.
        let otherName: String?
        let fileSize: Int64
        let modifiedAt: Int64

        /// Nil if the NAS didn't say how large the file is or when it was changed.
        /// Then nobody can tell whether it is still the same one, so it counts as a
        /// file that couldn't be read, and never as another one (decision 0017).
        init?(_ entry: FileEntry, path: RelativePath, otherName: String?) {
            guard let fileSize = entry.fileSize, fileSize >= 0,
                  let modifiedAt = entry.modifiedAt else {
                return nil
            }
            self.init(path: path, otherName: otherName, fileSize: fileSize, modifiedAt: modifiedAt)
        }

        /// The file that `item` was last seen with.
        init(of item: MediaItem) {
            self.init(
                path: item.path, otherName: item.otherName, fileSize: item.fileSize, modifiedAt: item.modifiedAt
            )
        }

        init(path: RelativePath, otherName: String?, fileSize: Int64, modifiedAt: Int64) {
            self.path = path
            self.otherName = otherName
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
        }

        /// Whether this is the file that `item` was last seen with, as far as size and time
        /// tell. If its time differs by less than a second, the item keeps the one it has,
        /// unless it has a label or keywords (`Comparison.isInDoubt`).
        func isFile(of item: MediaItem) -> Bool {
            KnownFile(item).isSameFile(size: fileSize, modifiedAt: modifiedAt)
        }
    }

    /// What to do with a video, whose details only ffprobe can read.
    enum FFprobeUse: Sendable {
        /// Without ffprobe, the read fails.
        case required
        /// Without it, the video counts as one that can't be read (`FileReading.lacksFFprobe`).
        case optional
        /// It is known to be missing, so nobody tries it again.
        case isMissing
    }

    /// What was read from a file, of what the caller asked for.
    struct FileReading: Sendable {
        /// Nil if it wasn't read, and `.unsupported` if it can't be decoded.
        var media: ResolvedMedia?
        /// Nil if it wasn't read, or if that failed.
        var fingerprint: ContentFingerprint?
        /// Whether something failed that also fails when the NAS is gone.
        var needsConnectionCheck = false
        /// Whether `media` is only `.unsupported` because ffprobe is missing.
        var lacksFFprobe = false

        /// Whether a later connection check can use the file: only one that could be read
        /// and isn't empty shows whether the NAS still answers.
        func showsThatNASAnswers(_ file: ListedFile) -> Bool {
            let isMediaRead = media.map { $0.kind != .unsupported } ?? false
            return file.fileSize > 0 && (isMediaRead || fingerprint != nil)
        }
    }

    struct ResolvedMedia: Sendable {
        let kind: MediaKind
        let metadata: TechnicalMetadata

        /// An unknown format or a file that can't be decoded. It stays visible
        /// in the catalog instead of disappearing.
        static let unsupported = ResolvedMedia(kind: .unsupported, metadata: .unsupported)
    }

    // Internal so the focused extension files can share actor state; the
    // actor itself still serializes all access.
    let store: any CatalogStore
    // Private so the extension files must go through `currentWriter(for:)`.
    private let writer: any CatalogWriter
    let fileSystem: any FileSystem
    let decoder: any ImageDecoder
    let connection: any VolumeConnection
    let contentHasher: any ContentHasher
    let clock: any CatalogClock
    /// Shared by index jobs and rescans. It also says how many files each of them
    /// reads at once (`readTogether`).
    let reader: NASReader
    /// For `nasAnswers` alone.
    let repeatedCheckReader: NASReader
    let batchSize: Int
    let connectionChecker: ConnectionChecker
    private let slowFolderStore: any SlowFolderStore
    /// The sizes of new and changed files that opening a folder found and no check has compared
    /// yet. One of them may be a moved photo that waits for its label. The next check begins with
    /// them (`matchLeftovers`).
    ///
    /// Kept here and not in the report of the rescan, because that can fail after it has saved
    /// some files. After quitting, they are photos without a fingerprint like any other.
    var openedFileSizes: Set<Int64> = []
    /// IDs of items whose fingerprints wait to be read, and those being read.
    var itemsToFingerprint: Set<Int64> = []
    /// Reads them one after another. Nil if none wait.
    var fingerprintTask: Task<Void, Never>?
    /// Where reading photos outside of a check found another photo than the one the user
    /// seemed to label. The window has to show that. Only one task can listen.
    ///
    /// An `AsyncStream` keeps what is sent until somebody asks for the next value.
    public nonisolated let foundPhotos: AsyncStream<FoundChanges>
    let sendFoundPhotos: AsyncStream<FoundChanges>.Continuation
    /// Called before an item stands for another photo in the same place, with the same size
    /// and time. Its pictures have to be made again, because no cache can see that.
    let forgetPictures: @Sendable (MediaItem) async -> Void
    private var lastRunNumber: UInt64 = 0
    /// The only run or rescan that may write, or nil when none is active.
    private(set) var currentRun: RunToken? {
        // `didSet` runs after every change. The numbers of an earlier run would
        // be wrong for the next one.
        didSet { progressStore.value = nil }
    }

    private let progressStore = IndexProgressStore()
    private let failureTimeStore = FolderFailureTimes()

    /// When index jobs last failed to read each folder, by its ID, in milliseconds since the Unix
    /// epoch. Only since this indexer was made. Like `progress`, it never waits.
    public nonisolated var failureTimes: [Int64: Int64] {
        failureTimeStore.all
    }

    /// How far the running index job is, or nil when none runs. The app asks for
    /// it several times a second, so it never reads the catalog and, being
    /// `nonisolated`, never waits for this actor.
    public nonisolated var progress: IndexProgress? {
        progressStore.value
    }

    /// Creates an indexer with injected I/O, clock and deterministic random seed.
    ///
    /// `randomSeed` decides which files connection checks read. `batchSize`
    /// is clamped to at least 1.
    /// Tests that depend on the order of reads pass a reader with `maxReads: 1`.
    public init(
        store: any CatalogStore,
        writer: any CatalogWriter,
        fileSystem: any FileSystem,
        decoder: any ImageDecoder,
        connection: any VolumeConnection,
        contentHasher: any ContentHasher,
        clock: any CatalogClock,
        randomSeed: UInt64,
        batchSize: Int = 200,
        reader: NASReader = NASReader(),
        repeatedCheckReader: NASReader = NASReader(maxReads: 1, maxThreads: 1),
        slowFolderStore: any SlowFolderStore = EphemeralSlowFolderStore(),
        forgetPictures: @escaping @Sendable (MediaItem) async -> Void = { _ in }
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.decoder = decoder
        self.connection = connection
        self.contentHasher = contentHasher
        self.clock = clock
        self.reader = reader
        self.repeatedCheckReader = repeatedCheckReader
        self.slowFolderStore = slowFolderStore
        self.batchSize = max(1, batchSize)
        connectionChecker = ConnectionChecker(store: store, connection: connection, randomSeed: randomSeed)
        self.forgetPictures = forgetPictures
        (foundPhotos, sendFoundPhotos) = AsyncStream.makeStream()
    }

    /// Ends the task that listens to `foundPhotos`.
    deinit {
        sendFoundPhotos.finish()
    }

    /// Makes a new run current, taking over from any earlier one.
    func beginRun(_ kind: RunToken.Kind) -> RunToken {
        lastRunNumber += 1
        let run = RunToken(number: lastRunNumber, kind: kind)
        currentRun = run
        return run
    }

    /// Forgets a finished run, unless a newer one has already taken over.
    func endRun(_ run: RunToken) {
        if currentRun == run {
            currentRun = nil
        }
    }

    /// Throws `CancellationError` if the run was canceled or lost its token.
    func checkCanContinue(_ run: RunToken) throws {
        try Task.checkCancellation()
        _ = try currentWriter(for: run)
    }

    /// Reports the folders `run` is done with, those it has found and the one it reads
    /// next, with those above it.
    private func reportFolders(
        finished: Int, found: Int, finishedShare: Double, reading: [Int64], isResumed: Bool, run: RunToken
    ) {
        guard currentRun == run else {
            return
        }
        progressStore.value = IndexProgress(
            finishedFolderCount: finished,
            foundFolderCount: found,
            finishedShare: finishedShare,
            mediaCount: progress?.mediaCount ?? 0,
            isResumed: isResumed,
            readingFolderIDs: reading
        )
    }

    /// Adds the photos and videos among `drafts`, which `run` just stored.
    func reportStored(_ drafts: [MediaItemDraft], run: RunToken) {
        guard currentRun == run, var progress else {
            return
        }
        progress.mediaCount += drafts.count { $0.kind != .unsupported }
        progressStore.value = progress
    }

    /// The catalog writer, for the current run only.
    ///
    /// Ask again for every write and never keep the result across an `await`,
    /// where a newer run can take over. Nothing can run between this check and
    /// the write itself, because neither suspends.
    func currentWriter(for run: RunToken) throws -> any CatalogWriter {
        guard currentRun == run else {
            throw CancellationError()
        }
        return writer
    }

    /// The catalog writer for what was read outside of any run (`readFingerprints`). That
    /// needs no token, because the catalog compares it with what it has by then.
    var writerWithoutRun: any CatalogWriter { writer }

    /// Interrupts a job that is `running` in the catalog, so that its folders
    /// follow the stop rule and the job can be resumed or abandoned instead of
    /// leaving the catalog stuck.
    private func interruptRunningJob(_ job: IndexJob) throws {
        guard let interrupted = try writer.interruptActiveIndexJob(),
              interrupted.id == job.id,
              interrupted.status == .interrupted else {
            throw IndexingError.interruptionFailed
        }
    }

    /// Deletes the queued or interrupted job. Folders and items it has already
    /// indexed stay.
    ///
    /// Returns false when there is no active job. While an index run is
    /// working on the job, this throws `CatalogError.indexJobAlreadyActive`:
    /// pause it first. A job left `running` by a crash is interrupted first.
    /// A run that hasn't started its job yet, because it still looks up the
    /// volume, loses its token and won't start it.
    public func abandonJob() throws -> Bool {
        guard let active = try store.activeIndexJob() else {
            return false
        }
        if active.status == .running {
            guard currentRun?.kind != .indexJob else {
                throw CatalogError.indexJobAlreadyActive
            }
            try interruptRunningJob(active)
        }
        guard try writer.abandonActiveIndexJob() != nil else {
            return false
        }
        if currentRun?.kind == .indexJob {
            currentRun = nil
        }
        return true
    }

    /// Whether there are new folders inside chosen ones to index, and no other
    /// job to wait for.
    public func hasNewChosenFolders() throws -> Bool {
        try store.activeIndexJob() == nil && store.automaticIndexScope() != nil
    }

    /// Queues an automatic job for new folders inside chosen ones, and returns
    /// it. Returns nil if there are none or another job is active.
    public func queueAutomaticJob() throws -> IndexJob? {
        try writer.queueAutomaticIndexJob()
    }

    /// Interrupts an automatic job that a crash left `running`, so that the
    /// user's own job can replace it. Does nothing while a run works on it.
    public func interruptLeftoverAutomaticJob() throws {
        guard currentRun?.kind != .indexJob,
              let active = try store.activeIndexJob(),
              active.isAutomatic, active.status == .running else {
            return
        }
        try interruptRunningJob(active)
    }

    /// The folders that already took too long in a job that goes on. A job that never ran has
    /// none. Whatever is remembered then is of an earlier one, or even of another catalog,
    /// where the same number stood for another job.
    private func rememberedSlowFolderIDs(of job: IndexJob, isResumed: Bool) -> Set<Int64> {
        guard isResumed else {
            slowFolderStore.save(nil)
            return []
        }
        return slowFolderStore.load().flatMap { $0.jobID == job.id ? $0.folderIDs : nil } ?? []
    }

    /// Starts and completes the next queued or interrupted job, if any.
    ///
    /// Returns nil when there is no active job. A job found already `running`
    /// is interrupted first: it is either an orphan of a crash or belongs to an
    /// earlier run that this one takes over from (see `CatalogIndexer`). Before
    /// starting the job, the root volume's mount is looked up; an unmounted
    /// volume throws `IndexingError.volumeUnavailable`, and one that doesn't
    /// answer throws `.volumeDisconnected`. Both leave a queued or interrupted
    /// job unchanged (an orphan stays interrupted and resumable). Errors that
    /// aren't about one folder, and cancellation, interrupt the job before being
    /// rethrown.
    public func runNextJob() async throws -> IndexingReport? {
        try Task.checkCancellation()
        guard let active = try store.activeIndexJob() else {
            return nil
        }
        if active.status == .running {
            // With no current run, this job is an orphan left by a killed or
            // crashed process. Otherwise an earlier run is still working on it.
            // That run must stop even if this one can't start below.
            try interruptRunningJob(active)
            currentRun = nil
        } else if active.status != .queued && active.status != .interrupted {
            return nil
        }
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard root.id == active.rootID else {
            throw CatalogError.invalidStoredData
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        // The run needs its token before the first `await`: another run could
        // start, or the job be abandoned, while this one looks up the volume.
        let run = beginRun(.indexJob)
        // `defer` runs on every way out of the function, including `throw`.
        defer { endRun(run) }
        let connection = try await connect(to: volume, rootID: root.id)
        try Task.checkCancellation()
        guard let job = try currentWriter(for: run).startNextIndexJob() else {
            return nil
        }

        // Only a job that never ran is still queued.
        let isResumed = active.status != .queued
        // The next folder is the last one, because removing that moves no others.
        var worklist: [Folder] = []
        var finishedFolders = 0
        // How much of the run the finished folders are (`IndexProgress.finishedShare`), and
        // how much each of those is that were found on the way.
        var finishedShare = 0.0
        var shares: [Int64: Double] = [:]
        var seenFolderIDs: Set<Int64> = []
        var skippedFolderIDs: Set<Int64> = []
        // The slow folders, each with what is known inside it. They take their turns once the
        // worklist is empty, and are in the same order as that one.
        var slowFolders: [[Folder]] = []
        // Those that took too long in this job, also before it was interrupted.
        var slowFolderIDs = rememberedSlowFolderIDs(of: job, isResumed: isResumed)
        var folderTriedAgainID: Int64?
        // A slow folder can fail twice, but is only one folder.
        var failedInARow: Set<Int64> = []
        var processedFolders = 0
        var mediaCount = 0
        do {
            // Load, validate and sort the folder tree once, not once per folder. Each
            // folder is finished with everything inside it before the next one begins,
            // so that the first ones can be used while the job goes on.
            let folders = try store.folders()
            let covered = try job.coveredFolderIDs(in: folders)
            worklist = folders
                .filter { covered.contains($0.id) && $0.indexState == .indexing }
                .sorted { $1.path.isBeforeInTree($0.path) }
            seenFolderIDs = Set(worklist.map(\.id))
            let knownFolderShare = 1 / Double(max(worklist.count, 1))
            // The folder that each one is in. The root folder is in none.
            var parentIDs: [Int64: Int64] = [:]
            parentIDs.reserveCapacity(folders.count)
            for folder in folders {
                parentIDs[folder.id] = folder.parentID
            }

            /// Leaves `folder` and everything inside it for the end of the job.
            func setAside(_ folder: Folder) {
                var group = [folder]
                // What is inside it would have come next, so it is at the end.
                while let inside = worklist.last, inside.path.isInside(folder.path) {
                    group.append(inside)
                    worklist.removeLast()
                }
                slowFolders.append(group.reversed())
            }

            while true {
                if worklist.isEmpty, !slowFolders.isEmpty {
                    worklist = slowFolders.removeFirst()
                    folderTriedAgainID = worklist.last?.id
                }
                guard let next = worklist.last else {
                    break
                }
                if slowFolderIDs.contains(next.id), next.id != folderTriedAgainID {
                    // It was too slow before the job was interrupted.
                    worklist.removeLast()
                    setAside(next)
                    continue
                }
                try Task.checkCancellation()
                reportFolders(
                    finished: finishedFolders,
                    found: finishedFolders + worklist.count + slowFolders.reduce(0) { $0 + $1.count },
                    finishedShare: finishedShare,
                    // Goes up from the folder until there is none above.
                    reading: Array(sequence(first: next.id) { parentIDs[$0] }),
                    isResumed: isResumed,
                    run: run
                )
                let folderID = next.id
                worklist.removeLast()
                finishedFolders += 1
                let share = shares.removeValue(forKey: folderID) ?? knownFolderShare
                finishedShare += share
                guard !skippedFolderIDs.contains(folderID) else {
                    continue
                }
                // Read the folder again: listing one above it may have changed
                // how its path is spelled since the list was made.
                guard let folder = try store.folder(id: folderID) else {
                    throw CatalogError.folderNotFound(folderID)
                }
                let contents: FolderIndexResult
                do {
                    contents = try await indexFolderContents(
                        folder: folder,
                        job: job,
                        entries: try await listEntries(of: folder, mountPath: connection.mount.path),
                        connection: connection,
                        run: run
                    )
                } catch {
                    guard let failure = FolderFailure(indexingError: error) else {
                        throw error
                    }
                    let isGone = try await isGone(
                        folder,
                        afterFailedListing: error,
                        connection: connection,
                        run: run
                    )
                    // Only the current run may remember a slow folder either.
                    try checkCanContinue(run)
                    if isGone {
                        skippedFolderIDs.formUnion(
                            try currentWriter(for: run).markFolderMissing(folderID: folder.id)
                        )
                        continue
                    }
                    if failure == .timedOut, slowFolderIDs.insert(folderID).inserted {
                        // Not a failure yet. It isn't done either, and gets its share back.
                        slowFolderStore.save(SlowFolders(jobID: job.id, folderIDs: slowFolderIDs))
                        setAside(next)
                        finishedFolders -= 1
                        finishedShare -= share
                        shares[folderID] = share
                    } else {
                        let writer = try currentWriter(for: run)
                        // First, so that whoever reads the failure from the catalog finds its time.
                        // The other way round, the user could dismiss a failure without its time,
                        // which would then bring it back. A time without its failure, also if
                        // saving that fails, says nothing: the folder is still `indexing`.
                        failureTimeStore.note(folderID: folder.id, at: clock.nowMilliseconds())
                        skippedFolderIDs.formUnion(
                            try writer.recordFolderFailure(
                                folderID: folder.id,
                                failure: failure
                            )
                        )
                    }
                    failedInARow.insert(folderID)
                    guard failedInARow.count < Self.maxFailuresInARow else {
                        throw IndexingError.tooManyFolderFailures
                    }
                    continue
                }
                try Task.checkCancellation()
                _ = try currentWriter(for: run).markFolderIndexed(
                    folderID: folder.id,
                    checkedAt: clock.nowMilliseconds()
                )
                skippedFolderIDs.formUnion(contents.missingFolderIDs)
                failedInARow = []
                processedFolders += 1
                mediaCount += contents.mediaCount
                var found: [Folder] = []
                for discovered in contents.discoveredFolders where discovered.indexState == .indexing {
                    if seenFolderIDs.insert(discovered.id).inserted {
                        parentIDs[discovered.id] = discovered.parentID
                        found.append(discovered)
                    }
                }
                if !found.isEmpty {
                    finishedShare -= share
                    for folder in found {
                        shares[folder.id] = share / Double(found.count)
                    }
                    // What was known inside this folder comes next, so it is at the end.
                    while let known = worklist.last, known.path.isInside(folder.path) {
                        found.append(known)
                        worklist.removeLast()
                    }
                    worklist += found.sorted { $1.path.isBeforeInTree($0.path) }
                }
            }
            try Task.checkCancellation()
            guard let completed = try currentWriter(for: run).completeActiveIndexJob() else {
                throw CatalogError.storageFailure
            }
            return IndexingReport(
                jobID: completed.id,
                processedFolderCount: processedFolders,
                indexedMediaCount: mediaCount,
                // The job is done, even if this can't be read. Then the message says only that.
                indexed: try? store.indexCoverage().map { coverage in
                    try IndexedFolders(of: completed, in: store.folders(), left: coverage.left) {
                        try store.photoAndVideoCount(inFolders: $0)
                    }
                }
            )
        } catch {
            // After losing its token, this run's error no longer matters, and
            // the running job is no longer its own to interrupt.
            let writer = try currentWriter(for: run)
            // Persist partial progress so the next call can resume without
            // re-walking completed folders. Never hide a failed interruption:
            // the caller must know the job may still be running and need
            // recovery.
            do {
                guard let interrupted = try writer.interruptActiveIndexJob(),
                      interrupted.id == job.id,
                      interrupted.status == .interrupted else {
                    throw IndexingError.interruptionFailed
                }
            } catch {
                throw IndexingError.interruptionFailed
            }
            throw error
        }
    }
}
