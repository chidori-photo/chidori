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

    /// One folder or file of a listing, with the name to use for it.
    struct ListedEntry: Sendable {
        let entry: FileEntry
        let path: RelativePath
        /// The second of two names that differ only by case or Unicode form.
        let otherName: String?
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

    // Internal so the focused extension files can share actor state; the
    // actor itself still serializes all access.
    let store: any CatalogStore & MoveMatchingCatalog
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
    private let waitingFolderStore: any WaitingFolderStore
    private let eventLog: EventLog?
    /// The sizes of new and changed files that opening a folder saved and no check has compared
    /// yet. One of them may be a moved photo that waits for its label. The next check begins with
    /// them (`matchLeftovers`).
    ///
    /// Kept here and not in the report of the rescan, because that can fail after it has saved
    /// some files. After quitting, they are photos without a fingerprint like any other.
    var openedFileSizes: Set<Int64> = []
    /// What matching has looked up before it was interrupted. It isn't kept for long (`RememberedLookups`).
    var rememberedLookups: RememberedLookups
    /// When a photo was last saved in each folder, by its ID. A folder can have said its time before that,
    /// so it says nothing about where such a photo came from (`hasOldPhotosOnly`).
    private var lastSaves: [Int64: Int64] = [:]
    /// The twins that couldn't be read and have held up a match because of that. Each does so only
    /// in one check. After quitting, it can do it once more.
    var failedTwinIDs: Set<Int64> = []
    /// The places that couldn't be looked up and the folders that couldn't be read, if they have held up a label,
    /// rating or keyword because of that, and the photos that waited. After quitting, both can happen once more.
    var earlierUnknownPlaces = UnknownPlaces()
    /// The labels, ratings and keywords that wait until certain folders were tried again. After quitting, the first
    /// check begins this anew.
    var labelsWaitingForFolders = LabelsWaitingForFolders()
    /// When the old place of a missing photo first seemed to have something else that can't be opened, by the item's
    /// ID (`isSurelyAnother`). If the photo is found and goes missing again, or another file is there, it begins anew.
    /// After quitting, it does too.
    var firstLooksWithoutOpening: [Int64: (missingSince: Int64, time: Duration, entry: FileEntry)] = [:]
    /// How many folders were listed because the user expanded them in the tree. That can happen while a check
    /// compares folders, which then ends (`takeNewNames`).
    var treeListings: UInt64 = 0
    /// The folders that have to be looked at again soon, because they, or some in them, may only have got another
    /// name (`compareRenamedFolders`). After quitting, all that waited (`waitingSince`).
    var foldersToCompare: Set<Int64>
    /// Since when a folder waits for that, by its ID, also before quitting.
    var waitingSince: [Int64: Int64] {
        // Written only if it changed: nearly every listing of a folder says that nothing in it waits.
        didSet { if waitingSince != oldValue { waitingFolderStore.save(waitingSince) } }
    }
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
    /// and time. Its pictures have to be made again, because no cache can see that. Use
    /// `forgetPictures(of:in:)`, which also tells the window.
    let forgetPictures: @Sendable (MediaItem) async -> Void
    private var lastRunNumber: UInt64 = 0
    /// The only run or rescan that may write, or nil when none is active.
    private(set) var currentRun: RunToken? {
        // `didSet` runs after every change. The numbers of an earlier run would
        // be wrong for the next one.
        didSet { progressStore.value = nil }
    }

    private let progressStore = ProgressStore<IndexProgress>()
    /// Not emptied with each run, because a check goes on after making way for others.
    private let checkProgressStore = ProgressStore<CheckProgress>()
    private let failureTimeStore = FolderFailureTimes()
    /// Like `progress`, asking it never waits.
    nonisolated let readFailures = KnownReadFailures()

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

    /// How far the check is that goes on, also while it makes way. `ChangeChecks` empties it, so
    /// it only counts while there is a check. Like `progress`, it never waits.
    public nonisolated var checkProgress: CheckProgress? {
        checkProgressStore.value
    }

    /// What index jobs and checks wait for now, or nil if they get on.
    public nonisolated var wait: NASWait? {
        reader.wait()
    }

    nonisolated func forgetCheckProgress() {
        checkProgressStore.value = nil
    }

    /// Creates an indexer with injected I/O, clock and deterministic random seed.
    ///
    /// `randomSeed` decides which files connection checks read. `batchSize`
    /// is clamped to at least 1.
    /// Tests that depend on the order of reads pass a reader with `maxReads: 1`.
    public init(
        store: any CatalogStore & MoveMatchingCatalog,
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
        waitingFolderStore: any WaitingFolderStore = EphemeralWaitingFolderStore(),
        eventLog: EventLog?,
        forgetPictures: @escaping @Sendable (MediaItem) async -> Void = { _ in }
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.decoder = decoder
        self.connection = connection
        self.contentHasher = contentHasher
        self.clock = clock
        rememberedLookups = RememberedLookups(clock: clock)
        self.reader = reader
        self.repeatedCheckReader = repeatedCheckReader
        self.slowFolderStore = slowFolderStore
        self.waitingFolderStore = waitingFolderStore
        waitingSince = waitingFolderStore.load()
        foldersToCompare = Set(waitingSince.keys)
        self.eventLog = eventLog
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

    /// Saves photos. All saving goes through this, because matching has to know in which folders some may
    /// have just arrived.
    func save(_ drafts: [MediaItemDraft], using writer: any CatalogWriter) throws {
        let now = clock.nowMilliseconds()
        for draft in drafts { lastSaves[draft.folderID] = now }
        try writer.upsertMediaItems(drafts)
    }

    /// Whether this check knows that all photos of a folder have been in it since before it asked the first
    /// folder for its time, and are still there, unless one was deleted or moved since.
    func hasOldPhotosOnly(_ folderID: Int64, _ rescan: ScheduledRescan) throws -> Bool {
        guard rescan.folderLook.saysNothingCameOrLeft(folderID, savedAt: lastSaves[folderID]) else { return false }
        // Whatever finds something undecided in a folder forgets its time.
        return try store.folder(id: folderID)?.listedModifiedAt != nil
    }

    /// Reports how far the check of `run` is, and the folder it is in.
    func reportCheck(_ amount: CheckProgress.Amount, in folder: RelativePath? = nil, run: RunToken) {
        if currentRun == run {
            checkProgressStore.value = CheckProgress(amount, readingFolder: folder)
        }
    }

    /// Reports how much of its work `run` is done with, and the folder it reads next, with those
    /// above it.
    private func reportFolders(of work: IndexJobWork, reading next: Folder, isResumed: Bool, run: RunToken) {
        guard currentRun == run else {
            return
        }
        progressStore.value = IndexProgress(
            finishedFolderCount: work.finishedFolderCount,
            foundFolderCount: work.foundFolderCount,
            finishedShare: work.finishedShare,
            mediaCount: progress?.mediaCount ?? 0,
            isResumed: isResumed,
            readingFolderIDs: work.folderIDs(upFrom: next),
            readingFolder: next.path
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
        // It can find out that photos have left many places, and takes long anyway.
        rememberedLookups.forget()

        // Only a job that never ran is still queued.
        let isResumed = active.status != .queued
        let slowFolderIDs = rememberedSlowFolderIDs(of: job, isResumed: isResumed)
        var processedFolders = 0
        var mediaCount = 0
        var entry: IndexJobEntry?
        do {
            // Read once, for the work and for the entry, which is there also if that fails.
            let folders = Result { try store.folders() }
            entry = eventLog.map {
                IndexJobEntry(in: $0, clock: clock, of: job, isResumed: isResumed, folders: (try? folders.get()) ?? [])
            }
            var work = try IndexJobWork(of: job, folders: folders.get(), slowFolderIDs: slowFolderIDs)
            // Also when an error ends the run. This runs before the `catch` below.
            defer {
                entry?.count(
                    work, indexedCount: processedFolders,
                    photoCount: (currentRun == run ? progress?.mediaCount : nil) ?? mediaCount)
            }
            while let next = work.next() {
                try Task.checkCancellation()
                reportFolders(of: work, reading: next, isResumed: isResumed, run: run)
                guard !work.skips(next) else {
                    work.skipNext()
                    continue
                }
                if let stored = try await indexNextFolder(
                    next, of: job, work: &work, connection: connection, run: run
                ) {
                    processedFolders += 1
                    mediaCount += stored
                }
            }
            try Task.checkCancellation()
            guard let completed = try currentWriter(for: run).completeActiveIndexJob() else {
                throw CatalogError.storageFailure
            }
            entry?.count(work, indexedCount: processedFolders, photoCount: progress?.mediaCount ?? mediaCount)
            entry?.end(.done)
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
            // Before anything here can throw another error.
            entry?.end(after: currentRun == run ? error : CancellationError())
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

    /// Reads `next`, the next folder of `work`, saves what is in it and tells `work` how that went.
    ///
    /// Returns how many files it stored, or nil if the folder couldn't be read and the job goes on
    /// without it, for good or until its end. Anything that isn't about this one folder is thrown.
    private func indexNextFolder(
        _ next: Folder, of job: IndexJob, work: inout IndexJobWork, connection: RunConnection, run: RunToken
    ) async throws -> Int? {
        // Read the folder again: listing one above it may have changed
        // how its path is spelled since the list was made.
        guard let folder = try store.folder(id: next.id) else {
            throw CatalogError.folderNotFound(next.id)
        }
        let contents: FolderIndexResult
        do {
            contents = try await indexFolderContents(folder: folder, job: job, connection: connection, run: run)
        } catch {
            try await goOn(without: folder, after: error, in: job, work: &work, connection: connection, run: run)
            return nil
        }
        try Task.checkCancellation()
        _ = try currentWriter(for: run).markFolderIndexed(
            folderID: folder.id,
            checkedAt: clock.nowMilliseconds()
        )
        noteCanBeRead(folder.id)
        work.finishNext(listing: contents.discoveredFolders, missingFolderIDs: contents.missingFolderIDs)
        return contents.mediaCount
    }

    /// Notes in the catalog and in `work` why its next folder couldn't be read. Throws `error` if
    /// it isn't about this one folder, and `tooManyFolderFailures` if too many failed in a row.
    private func goOn(
        without folder: Folder, after error: any Error, in job: IndexJob, work: inout IndexJobWork,
        connection: RunConnection, run: RunToken
    ) async throws {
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
            work.skipNext(with: try await markMissing(folder, run: run))
            return
        }
        if work.failNext(failure) {
            slowFolderStore.save(SlowFolders(jobID: job.id, folderIDs: work.slowFolderIDs))
        } else {
            let writer = try currentWriter(for: run)
            // First, so that whoever reads the failure from the catalog finds its time.
            // The other way round, the user could dismiss a failure without its time,
            // which would then bring it back. A time without its failure, also if
            // saving that fails, says nothing: the folder is still `indexing`.
            failureTimeStore.note(folderID: folder.id, at: clock.nowMilliseconds())
            work.leaveOutFailed(
                with: try writer.recordFolderFailure(
                    folderID: folder.id,
                    failure: failure
                )
            )
        }
        guard !work.hasTooManyFailures else {
            throw IndexingError.tooManyFolderFailures
        }
    }
}
