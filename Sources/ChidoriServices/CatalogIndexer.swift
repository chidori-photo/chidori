import ChidoriDomain

/// Runs queued or interrupted catalog index jobs against the mounted volume.
///
/// The actor owns the only indexing loop, so folder listings, decoder calls and
/// catalog writes are serialized. Each folder is processed parent-first: its
/// direct child folders are registered as `indexing`, its regular media files
/// are decoded and upserted in bounded batches, and then the folder is marked
/// `indexed`. On cancellation or failure the running job is interrupted so
/// in-progress folders become `stale` and a later call resumes unfinished
/// folders without re-walking already indexed ones.
public actor CatalogIndexer {
    private struct FolderIndexResult {
        let mediaCount: Int
        let discoveredFolders: [Folder]
    }

    private let store: any CatalogStore
    private let writer: any CatalogWriter
    private let fileSystem: any FileSystem
    private let decoder: any ImageDecoder
    private let mountResolver: any VolumeMountResolver
    private let contentHasher: any ContentHasher
    private let clock: any CatalogClock
    private let batchSize: Int
    private var randomGenerator: SplitMix64

    /// Creates an indexer with injected I/O, clock and deterministic random seed.
    ///
    /// `randomSeed` seeds SplitMix64 for new item random keys; existing items
    /// keep their persisted keys on upsert. `batchSize` is clamped to at least 1.
    public init(
        store: any CatalogStore,
        writer: any CatalogWriter,
        fileSystem: any FileSystem,
        decoder: any ImageDecoder,
        mountResolver: any VolumeMountResolver,
        contentHasher: any ContentHasher,
        clock: any CatalogClock,
        randomSeed: UInt64,
        batchSize: Int = 200
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.decoder = decoder
        self.mountResolver = mountResolver
        self.contentHasher = contentHasher
        self.clock = clock
        self.batchSize = max(1, batchSize)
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

    // Stub rescan entry point; implementation follows failing tests.
    public func rescanFolder(
        _ folderID: Int64,
        policy: RescanPolicy = .folderOpen
    ) async throws -> RescanReport {
        throw CatalogError.storageFailure
    }

    /// Lists a folder, distinguishing a genuine filesystem error from a volume
    /// that unmounted or remounted while the job was running.
    private func listEntries(
        at path: String,
        folderID: Int64,
        volume: Volume,
        mountPath: String
    ) throws -> [FileEntry] {
        do {
            return try fileSystem.listDirectory(atPath: path)
        } catch let error as FileSystemError {
            let stillMounted = VolumeMountPath.resolve(volume, using: mountResolver) == mountPath
            if error == .unavailable || !stillMounted {
                throw IndexingError.volumeDisconnected(folderID: folderID)
            }
            throw IndexingError.fileSystemFailure(folderID: folderID, error: error)
        }
    }

    private func indexFolderContents(
        folder: Folder,
        entries: [FileEntry],
        mountPath: String,
        volume: Volume
    ) async throws -> FolderIndexResult {
        // Sort by entry name so folder discovery and media batches are
        // deterministic even if a filesystem adapter returns unsorted results.
        let sortedEntries = entries.sorted { $0.name < $1.name }

        var discoveredFolders: [Folder] = []
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .directory, !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let childPath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            // Newly discovered descendants are immediately part of this job's
            // scope and must start as indexing so completion can succeed.
            let child = try writer.upsertFolder(
                volumeID: volume.id,
                parentID: folder.id,
                path: childPath,
                indexState: .indexing
            )
            discoveredFolders.append(child)
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .regularFile, !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let relativePath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: relativePath)
            let resolved = try await resolveMedia(
                entryName: entry.name,
                absolutePath: absolutePath,
                folderID: folder.id,
                volume: volume,
                mountPath: mountPath
            )
            let draft = try MediaItemDraft(
                volumeID: volume.id,
                folderID: folder.id,
                kind: resolved.kind,
                path: relativePath,
                randomKey: randomGenerator.nextRandomKey(),
                metadata: resolved.metadata,
                fileSize: max(0, entry.fileSize ?? 0),
                modifiedAt: entry.modifiedAt ?? 0,
                dateAdded: clock.nowMilliseconds()
            )
            drafts.append(draft)
            if drafts.count >= batchSize {
                try writer.upsertMediaItems(drafts)
                mediaCount += drafts.count
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty {
            try writer.upsertMediaItems(drafts)
            mediaCount += drafts.count
        }
        return FolderIndexResult(mediaCount: mediaCount, discoveredFolders: discoveredFolders)
    }

    private func resolveMedia(
        entryName: String,
        absolutePath: String,
        folderID: Int64,
        volume: Volume,
        mountPath: String
    ) async throws -> (kind: MediaKind, metadata: TechnicalMetadata) {
        switch EntryClassifier.mediaKind(forFileName: entryName) {
        case .photo:
            do {
                let metadata = try await decoder.photoMetadata(atPath: absolutePath)
                return (.photo, .photo(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(volume: volume, mountPath: mountPath, folderID: folderID)
                // Undecodable or timed-out photos remain visible as unsupported
                // items instead of disappearing from the catalog.
                return (.unsupported, .unsupported)
            }
        case .video:
            do {
                let metadata = try await decoder.videoMetadata(atPath: absolutePath)
                return (.video, .video(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(volume: volume, mountPath: mountPath, folderID: folderID)
                return (.unsupported, .unsupported)
            }
        case .unsupported:
            return (.unsupported, .unsupported)
        }
    }

    /// A decode failure is only treated as an unsupported-file fallback when
    /// the volume is still mounted at the same path; otherwise it may be a
    /// disconnect and must interrupt the job instead of persisting a false
    /// unsupported item.
    private func ensureStillMounted(
        volume: Volume,
        mountPath: String,
        folderID: Int64
    ) throws {
        guard VolumeMountPath.resolve(volume, using: mountResolver) == mountPath else {
            throw IndexingError.volumeDisconnected(folderID: folderID)
        }
    }

    /// Joins the volume mount path with a root-relative display path.
    private static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        let scalars = Array(mountPath.unicodeScalars)
        var count = scalars.count
        while count > 1 && scalars[count - 1] == "/" {
            count -= 1
        }
        var base = ""
        for scalar in scalars[..<count] {
            base.unicodeScalars.append(scalar)
        }
        if base == "/" {
            return "/" + relative.displayPath
        }
        return base + "/" + relative.displayPath
    }

    /// Builds a direct child path from a filesystem entry name.
    ///
    /// Entry names come from the NAS and are untrusted: names containing `/`,
    /// empty names, and `.`/`..` are rejected as malformed rather than treated
    /// as multi-component paths.
    private static func childPath(of parent: RelativePath, component: String) -> RelativePath? {
        guard !component.isEmpty,
              component != ".",
              component != "..",
              !component.unicodeScalars.contains("/") else {
            return nil
        }
        return try? RelativePath(parent.displayPath + "/" + component)
    }
}
