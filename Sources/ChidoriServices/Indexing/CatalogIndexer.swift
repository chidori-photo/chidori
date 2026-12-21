import ChidoriDomain

/// Runs queued or interrupted catalog index jobs against the mounted volume.
///
/// The actor owns the only indexing loop, so folder listings and catalog writes
/// are serialized. Photo/video metadata reads run concurrently up to
/// `metadataConcurrency` within a folder, because SMB metadata latency is
/// per-file and serial reads would take hours for a large library. Each folder
/// is processed parent-first: its direct child folders are registered as
/// `indexing`, its regular media files are decoded and upserted in bounded
/// batches in deterministic entry order, and then the folder is marked
/// `indexed`. On cancellation or failure the running job is interrupted so
/// in-progress folders become `stale` and a later call resumes unfinished
/// folders without re-walking already indexed ones.
public actor CatalogIndexer {
    struct FolderIndexResult {
        let mediaCount: Int
        let discoveredFolders: [Folder]
    }

    struct MediaIndexWork: Sendable {
        let entry: FileEntry
        let relativePath: RelativePath
        let absolutePath: String
    }

    struct ResolvedMedia: Sendable {
        let kind: MediaKind
        let metadata: TechnicalMetadata
    }

    // Internal so the focused extension files can share actor state; the
    // actor itself still serializes all access.
    let store: any CatalogStore
    let writer: any CatalogWriter
    let fileSystem: any FileSystem
    let decoder: any ImageDecoder
    let mountResolver: any VolumeMountResolver
    let contentHasher: any ContentHasher
    let clock: any CatalogClock
    let batchSize: Int
    let metadataConcurrency: Int
    var randomGenerator: SplitMix64

    /// Creates an indexer with injected I/O, clock and deterministic random seed.
    ///
    /// `randomSeed` seeds SplitMix64 for new item random keys; existing items
    /// keep their persisted keys on upsert. `batchSize` and
    /// `metadataConcurrency` are clamped to at least 1. The production app uses
    /// the default bounded concurrency of 8; tests inject 1 when they depend on
    /// serial call order.
    public init(
        store: any CatalogStore,
        writer: any CatalogWriter,
        fileSystem: any FileSystem,
        decoder: any ImageDecoder,
        mountResolver: any VolumeMountResolver,
        contentHasher: any ContentHasher,
        clock: any CatalogClock,
        randomSeed: UInt64,
        batchSize: Int = 200,
        metadataConcurrency: Int = 8
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.decoder = decoder
        self.mountResolver = mountResolver
        self.contentHasher = contentHasher
        self.clock = clock
        self.batchSize = max(1, batchSize)
        self.metadataConcurrency = max(1, metadataConcurrency)
        self.randomGenerator = SplitMix64(seed: randomSeed)
    }

    /// Starts and completes the next queued or interrupted job, if any.
    ///
    /// Returns nil when there is no queued or interrupted job. A job found
    /// already `running` is treated as an orphan and interrupted first, making
    /// its in-progress folders stale. Before starting the job, the root
    /// volume's absolute mount path is resolved; an unmounted volume throws
    /// `IndexingError.volumeUnavailable` and leaves a queued or interrupted
    /// job unchanged (an orphan stays interrupted and resumable). Errors and
    /// cancellation during processing interrupt the job before being rethrown.
    public func runNextJob() async throws -> IndexingReport? {
        try Task.checkCancellation()
        guard let active = try store.activeIndexJob() else {
            return nil
        }
        if active.status == .running {
            // This actor serializes runs, so a running job found before start
            // is an orphan left by a killed/crashed process. Interrupt it so
            // its in-progress folders become stale and startNextIndexJob can
            // resume the scope instead of leaving the catalog wedged.
            guard let recovered = try writer.interruptActiveIndexJob(),
                  recovered.id == active.id,
                  recovered.status == .interrupted else {
                throw IndexingError.interruptionFailed
            }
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
        guard let mountPath = VolumeMountPath.resolve(volume, using: mountResolver) else {
            throw IndexingError.volumeUnavailable
        }
        guard let job = try writer.startNextIndexJob() else {
            return nil
        }

        var worklist: [Folder] = []
        var seenFolderIDs: Set<Int64> = []
        var processedFolders = 0
        var mediaCount = 0
        do {
            // Load and validate the folder tree once, not once per folder:
            // newly discovered children get increasing IDs and are appended
            // to the worklist as their parent is processed.
            let folders = try store.folders()
            let covered = try job.scope.coveredFolderIDs(
                rootID: job.rootID,
                folders: folders
            )
            worklist = folders
                .filter { covered.contains($0.id) && $0.indexState == .indexing }
                .sorted { $0.id < $1.id }
            seenFolderIDs = Set(worklist.map(\.id))

            var nextFolderIndex = 0
            while nextFolderIndex < worklist.count {
                try Task.checkCancellation()
                let folder = worklist[nextFolderIndex]
                nextFolderIndex += 1
                let listed = try listEntries(
                    at: Self.absolutePath(mountPath: mountPath, relative: folder.path),
                    folderID: folder.id,
                    volume: volume,
                    mountPath: mountPath
                )
                let contents = try await indexFolderContents(
                    folder: folder,
                    entries: listed,
                    mountPath: mountPath,
                    volume: volume
                )
                try Task.checkCancellation()
                _ = try writer.markFolderIndexed(folderID: folder.id)
                processedFolders += 1
                mediaCount += contents.mediaCount
                for discovered in contents.discoveredFolders where discovered.indexState == .indexing {
                    if seenFolderIDs.insert(discovered.id).inserted {
                        worklist.append(discovered)
                    }
                }
            }
            try Task.checkCancellation()
            guard let completed = try writer.completeActiveIndexJob() else {
                throw CatalogError.storageFailure
            }
            return IndexingReport(
                jobID: completed.id,
                processedFolderCount: processedFolders,
                indexedMediaCount: mediaCount
            )
        } catch {
            // Persist partial progress as interrupted/stale so the next call
            // can resume without re-walking completed folders. Never hide a
            // failed interruption: the caller must know the job may still be
            // running and need recovery.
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
