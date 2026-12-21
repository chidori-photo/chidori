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
    private struct FolderIndexResult {
        let mediaCount: Int
        let discoveredFolders: [Folder]
    }

    private struct MediaIndexWork: Sendable {
        let entry: FileEntry
        let relativePath: RelativePath
        let absolutePath: String
    }

    private struct ResolvedMedia: Sendable {
        let kind: MediaKind
        let metadata: TechnicalMetadata
    }

    private let store: any CatalogStore
    private let writer: any CatalogWriter
    private let fileSystem: any FileSystem
    private let decoder: any ImageDecoder
    private let mountResolver: any VolumeMountResolver
    private let contentHasher: any ContentHasher
    private let clock: any CatalogClock
    private let batchSize: Int
    private let metadataConcurrency: Int
    private var randomGenerator: SplitMix64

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

    /// Rescans one indexed folder for external additions, changes, restores,
    /// missing files and newly discovered child folders.
    ///
    /// Folder-open rescans never call the content hasher, so browsing does not
    /// block on sampled NAS reads; scheduled rescans backfill quick fingerprints
    /// and auto-adopt unambiguous one-to-one renames or moves. Any failure after
    /// the folder is validated marks it `stale` without deleting catalog items.
    public func rescanFolder(
        _ folderID: Int64,
        policy: RescanPolicy = .folderOpen
    ) async throws -> RescanReport {
        try Task.checkCancellation()
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        guard folder.indexState == .indexed else {
            throw CatalogError.indexStateConflict(
                folderID: folder.id,
                expected: .indexed,
                actual: folder.indexState
            )
        }
        do {
            guard let root = try store.rootFolder() else {
                throw CatalogError.rootFolderNotFound
            }
            guard root.volumeID == folder.volumeID,
                  let volume = try store.volume(id: folder.volumeID) else {
                throw CatalogError.invalidStoredData
            }
            guard let mountPath = VolumeMountPath.resolve(volume, using: mountResolver) else {
                throw IndexingError.volumeUnavailable
            }
            let report = try await rescanFolderContents(
                folder: folder,
                volume: volume,
                mountPath: mountPath,
                policy: policy
            )
            try Task.checkCancellation()
            return report
        } catch {
            do {
                _ = try writer.markFolderStale(folderID: folder.id)
            } catch {
                throw IndexingError.staleUpdateFailed
            }
            throw error
        }
    }

    private struct RescanDiskItem {
        let entry: FileEntry
        let path: RelativePath
        let fileSize: Int64
        let modifiedAt: Int64
    }

    private func rescanFolderContents(
        folder: Folder,
        volume: Volume,
        mountPath: String,
        policy: RescanPolicy
    ) async throws -> RescanReport {
        let listed = try listEntries(
            at: Self.absolutePath(mountPath: mountPath, relative: folder.path),
            folderID: folder.id,
            volume: volume,
            mountPath: mountPath
        )
        try Task.checkCancellation()
        let sortedEntries = listed.sorted { $0.name < $1.name }

        // Register newly discovered direct child folders as notIndexed so they
        // stay honestly unindexed until a later explicit scope includes them.
        var existingChildrenByKey: [String: Folder] = [:]
        for child in try store.childFolders(parentID: folder.id) {
            guard existingChildrenByKey[child.path.canonicalKey] == nil else {
                throw CatalogError.invalidStoredData
            }
            existingChildrenByKey[child.path.canonicalKey] = child
        }
        var seenDirectoryKeys: Set<String> = []
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .directory,
                  !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let childPath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            guard seenDirectoryKeys.insert(childPath.canonicalKey).inserted else {
                throw CatalogError.pathCollision(
                    volumeID: volume.id,
                    canonicalKey: childPath.canonicalKey
                )
            }
            if let existing = existingChildrenByKey[childPath.canonicalKey] {
                guard existing.path.hasSameDisplaySpelling(as: childPath) else {
                    throw CatalogError.pathCollision(
                        volumeID: volume.id,
                        canonicalKey: childPath.canonicalKey
                    )
                }
            } else {
                _ = try writer.upsertFolder(
                    volumeID: volume.id,
                    parentID: folder.id,
                    path: childPath,
                    indexState: .notIndexed
                )
            }
        }

        var diskItems: [RescanDiskItem] = []
        var diskKeys: Set<String> = []
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .regularFile,
                  !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let relativePath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            guard diskKeys.insert(relativePath.canonicalKey).inserted else {
                throw CatalogError.pathCollision(
                    volumeID: volume.id,
                    canonicalKey: relativePath.canonicalKey
                )
            }
            diskItems.append(RescanDiskItem(
                entry: entry,
                path: relativePath,
                fileSize: max(0, entry.fileSize ?? 0),
                modifiedAt: entry.modifiedAt ?? 0
            ))
        }

        let existingItems = try store.mediaItems(inFolder: folder.id)
        var existingByKey: [String: MediaItem] = [:]
        var existingByID: [Int64: MediaItem] = [:]
        for item in existingItems {
            guard existingByKey[item.path.canonicalKey] == nil,
                  existingByID[item.id] == nil else {
                throw CatalogError.invalidStoredData
            }
            existingByKey[item.path.canonicalKey] = item
            existingByID[item.id] = item
        }
        for disk in diskItems {
            if let existing = existingByKey[disk.path.canonicalKey] {
                guard existing.path.hasSameDisplaySpelling(as: disk.path) else {
                    throw CatalogError.pathCollision(
                        volumeID: volume.id,
                        canonicalKey: disk.path.canonicalKey
                    )
                }
            }
        }

        var missingCandidates: [MissingMediaCandidate] = []
        var newlyMissingIDs: [Int64] = []
        for item in existingItems where !diskKeys.contains(item.path.canonicalKey) {
            missingCandidates.append(try MissingMediaCandidate(
                itemID: item.id,
                fileSize: item.fileSize,
                fingerprint: item.contentFingerprint
            ))
            if !item.isMissing {
                newlyMissingIDs.append(item.id)
            }
        }

        // Folder-open rescans never hash. Scheduled rescans hash every new path
        // (so future renames can match and new items are backfilled) and any
        // existing item still lacking a fingerprint.
        var diskFingerprints: [String: ContentFingerprint] = [:]
        if policy == .scheduled {
            for disk in diskItems {
                try Task.checkCancellation()
                let key = disk.path.canonicalKey
                let existing = existingByKey[key]
                let needsHash = existing == nil
                    || existing?.contentFingerprint == nil
                    || existing?.isProvisional == true
                guard needsHash else {
                    continue
                }
                let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
                if let fingerprint = try await rescanFingerprint(
                    atPath: absolutePath,
                    expectedSize: disk.fileSize,
                    folderID: folder.id,
                    volume: volume,
                    mountPath: mountPath
                ) {
                    diskFingerprints[key] = fingerprint
                }
            }
        }

        var matches: [RenameMoveMatch] = []
        if policy == .scheduled, !missingCandidates.isEmpty {
            var newPathCandidates: [NewPathCandidate] = []
            for disk in diskItems {
                let existing = existingByKey[disk.path.canonicalKey]
                guard existing == nil || existing?.isProvisional == true else {
                    continue
                }
                newPathCandidates.append(try NewPathCandidate(
                    path: disk.path,
                    fileSize: disk.fileSize,
                    fingerprint: diskFingerprints[disk.path.canonicalKey]
                ))
            }
            matches = try RenameMoveMatcher.match(
                missingItems: missingCandidates,
                newPaths: newPathCandidates
            )
        }
        var matchedItemByNewKey: [String: MediaItem] = [:]
        var matchedProvisionalIDByNewKey: [String: Int64] = [:]
        var matchedItemIDs: Set<Int64> = []
        for match in matches {
            guard let item = existingByID[match.itemID] else {
                throw CatalogError.invalidStoredData
            }
            let key = match.newPath.canonicalKey
            matchedItemByNewKey[key] = item
            matchedItemIDs.insert(match.itemID)
            if let existingAtNewPath = existingByKey[key] {
                guard existingAtNewPath.isProvisional else {
                    throw CatalogError.invalidStoredData
                }
                matchedProvisionalIDByNewKey[key] = existingAtNewPath.id
            }
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var adoptions: [RenameMoveAdoption] = []
        adoptions.reserveCapacity(matches.count)
        var added = 0
        var updated = 0
        var adopted = 0
        for disk in diskItems {
            try Task.checkCancellation()
            let key = disk.path.canonicalKey
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
            if let matched = matchedItemByNewKey[key] {
                let resolved = try await Self.resolveMedia(
                    entryName: disk.entry.name,
                    absolutePath: absolutePath,
                    folderID: folder.id,
                    volume: volume,
                    mountPath: mountPath,
                    decoder: decoder,
                    mountResolver: mountResolver
                )
                let candidate = try MediaItem(
                    id: matched.id,
                    volumeID: matched.volumeID,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    randomKey: matched.randomKey,
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: matched.dateAdded,
                    contentFingerprint: matched.contentFingerprint
                )
                adoptions.append(RenameMoveAdoption(
                    item: candidate,
                    removeProvisionalID: matchedProvisionalIDByNewKey[key]
                ))
                adopted += 1
                continue
            }
            if let existing = existingByKey[key] {
                let changed = existing.isMissing
                    || existing.fileSize != disk.fileSize
                    || existing.modifiedAt != disk.modifiedAt
                if changed {
                    let resolved = try await Self.resolveMedia(
                        entryName: disk.entry.name,
                        absolutePath: absolutePath,
                        folderID: folder.id,
                        volume: volume,
                        mountPath: mountPath,
                        decoder: decoder,
                        mountResolver: mountResolver
                    )
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: resolved.kind,
                        path: disk.path,
                        randomKey: existing.randomKey,
                        metadata: resolved.metadata,
                        fileSize: disk.fileSize,
                        modifiedAt: disk.modifiedAt,
                        dateAdded: existing.dateAdded,
                        contentFingerprint: diskFingerprints[key],
                        isProvisional: existing.isProvisional && diskFingerprints[key] == nil
                    ))
                    updated += 1
                } else if policy == .scheduled,
                          let fingerprint = diskFingerprints[key],
                          existing.contentFingerprint == nil || existing.isProvisional {
                    // Backfill fingerprint without changing identity or counts;
                    // a provisional item is now a regular hashed item.
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: existing.kind,
                        path: existing.path,
                        randomKey: existing.randomKey,
                        metadata: existing.metadata,
                        fileSize: existing.fileSize,
                        modifiedAt: existing.modifiedAt,
                        dateAdded: existing.dateAdded,
                        contentFingerprint: fingerprint,
                        isProvisional: false
                    ))
                }
            } else {
                let resolved = try await Self.resolveMedia(
                    entryName: disk.entry.name,
                    absolutePath: absolutePath,
                    folderID: folder.id,
                    volume: volume,
                    mountPath: mountPath,
                    decoder: decoder,
                    mountResolver: mountResolver
                )
                drafts.append(try MediaItemDraft(
                    volumeID: volume.id,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    randomKey: randomGenerator.nextRandomKey(),
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: clock.nowMilliseconds(),
                    contentFingerprint: diskFingerprints[key],
                    isProvisional: policy == .folderOpen || diskFingerprints[key] == nil
                ))
                added += 1
            }
            if drafts.count >= batchSize {
                try writer.upsertMediaItems(drafts)
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty {
            try writer.upsertMediaItems(drafts)
        }
        // Mark absent items missing and reconcile matched renames/moves in one
        // transaction so a failure cannot leave a matched item half-adopted.
        if !newlyMissingIDs.isEmpty || !adoptions.isEmpty {
            _ = try writer.applyRenameMoveAdoptions(
                markingMissingIDs: newlyMissingIDs,
                adoptions: adoptions
            )
        }
        let adoptedNewlyMissing = newlyMissingIDs.filter { matchedItemIDs.contains($0) }.count
        return RescanReport(
            folderID: folder.id,
            addedItemCount: added,
            updatedItemCount: updated,
            newlyMissingItemCount: newlyMissingIDs.count - adoptedNewlyMissing,
            adoptedRenameMoveCount: adopted
        )
    }

    /// Hashes one present path for a scheduled rescan. Cancellation propagates,
    /// and a lost mount becomes a disconnect; other per-file hashing errors
    /// leave the fingerprint absent so the rescan can still record the file.
    private func rescanFingerprint(
        atPath path: String,
        expectedSize: Int64,
        folderID: Int64,
        volume: Volume,
        mountPath: String
    ) async throws -> ContentFingerprint? {
        do {
            let fingerprint = try await contentHasher.quickFingerprint(atPath: path)
            guard fingerprint.fileSize == expectedSize else {
                return nil
            }
            return fingerprint
        } catch is CancellationError {
            throw CancellationError()
        } catch ContentHashingError.unavailable {
            try Self.ensureStillMounted(
                volume: volume,
                mountPath: mountPath,
                folderID: folderID,
                mountResolver: mountResolver
            )
            throw IndexingError.volumeDisconnected(folderID: folderID)
        } catch {
            return nil
        }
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

        // Preserve provisional provenance across reindex jobs: an item created
        // by a folder-open rescans without a fingerprint must still be eligible
        // for scheduled rename/move reconciliation after its folder is reindexed.
        var existingItemsByKey: [String: MediaItem] = [:]
        for item in try store.mediaItems(inFolder: folder.id) {
            guard existingItemsByKey[item.path.canonicalKey] == nil else {
                throw CatalogError.invalidStoredData
            }
            existingItemsByKey[item.path.canonicalKey] = item
        }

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

        let mediaWork: [MediaIndexWork] = sortedEntries.compactMap { entry in
            guard entry.kind == .regularFile, !EntryClassifier.isJunk(name: entry.name) else {
                return nil
            }
            guard let relativePath = Self.childPath(of: folder.path, component: entry.name) else {
                return nil
            }
            return MediaIndexWork(
                entry: entry,
                relativePath: relativePath,
                absolutePath: Self.absolutePath(mountPath: mountPath, relative: relativePath)
            )
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        // Bound in-flight metadata reads and the number resolved before a batch
        // flush. Results are reassembled in entry order so drafts, random keys
        // and batch boundaries stay deterministic.
        let chunkLimit = max(1, min(metadataConcurrency, batchSize))
        let decoder = self.decoder
        let mountResolver = self.mountResolver
        var workIndex = 0
        while workIndex < mediaWork.count {
            try Task.checkCancellation()
            let end = min(workIndex + chunkLimit, mediaWork.count)
            let chunk = Array(mediaWork[workIndex..<end])
            // Child failures are returned as outcomes instead of throwing out
            // of the group, so successful entries before a failure can still
            // fill and flush a batch in entry order like serial indexing.
            let outcomes: [(Int, Result<ResolvedMedia, any Error>)] = await withTaskGroup(
                of: (Int, Result<ResolvedMedia, any Error>).self
            ) { group in
                for (offset, work) in chunk.enumerated() {
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            let media = try await Self.resolveMedia(
                                entryName: work.entry.name,
                                absolutePath: work.absolutePath,
                                folderID: folder.id,
                                volume: volume,
                                mountPath: mountPath,
                                decoder: decoder,
                                mountResolver: mountResolver
                            )
                            return (offset, .success(media))
                        } catch {
                            return (offset, .failure(error))
                        }
                    }
                }
                var results: [(Int, Result<ResolvedMedia, any Error>)] = []
                results.reserveCapacity(chunk.count)
                for await result in group {
                    results.append(result)
                }
                return results.sorted { $0.0 < $1.0 }
            }
            // A decoder may ignore cancellation while a synchronous read is in
            // flight; check before reassembling/flushing so a paused job never
            // marks the current folder indexed afterwards.
            if Task.isCancelled {
                throw CancellationError()
            }
            for (offset, outcome) in outcomes {
                try Task.checkCancellation()
                let media: ResolvedMedia
                switch outcome {
                case .success(let resolved):
                    media = resolved
                case .failure(let error):
                    throw error
                }
                let work = chunk[offset]
                let draft = try MediaItemDraft(
                    volumeID: volume.id,
                    folderID: folder.id,
                    kind: media.kind,
                    path: work.relativePath,
                    randomKey: randomGenerator.nextRandomKey(),
                    metadata: media.metadata,
                    fileSize: max(0, work.entry.fileSize ?? 0),
                    modifiedAt: work.entry.modifiedAt ?? 0,
                    dateAdded: clock.nowMilliseconds(),
                    isProvisional: existingItemsByKey[work.relativePath.canonicalKey]?.isProvisional ?? false
                )
                drafts.append(draft)
                if drafts.count >= batchSize {
                    try writer.upsertMediaItems(drafts)
                    mediaCount += drafts.count
                    drafts.removeAll(keepingCapacity: true)
                }
            }
            workIndex = end
        }
        if !drafts.isEmpty {
            try writer.upsertMediaItems(drafts)
            mediaCount += drafts.count
        }
        return FolderIndexResult(mediaCount: mediaCount, discoveredFolders: discoveredFolders)
    }

    private static func resolveMedia(
        entryName: String,
        absolutePath: String,
        folderID: Int64,
        volume: Volume,
        mountPath: String,
        decoder: any ImageDecoder,
        mountResolver: any VolumeMountResolver
    ) async throws -> ResolvedMedia {
        switch EntryClassifier.mediaKind(forFileName: entryName) {
        case .photo:
            do {
                let metadata = try await decoder.photoMetadata(atPath: absolutePath)
                return ResolvedMedia(kind: .photo, metadata: .photo(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(
                    volume: volume,
                    mountPath: mountPath,
                    folderID: folderID,
                    mountResolver: mountResolver
                )
                // Undecodable or timed-out photos remain visible as unsupported
                // items instead of disappearing from the catalog.
                return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
            }
        case .video:
            do {
                let metadata = try await decoder.videoMetadata(atPath: absolutePath)
                return ResolvedMedia(kind: .video, metadata: .video(metadata))
            } catch ImageDecodingError.toolUnavailable {
                throw IndexingError.imageDecoderUnavailable
            } catch is CancellationError {
                throw CancellationError()
            } catch is ImageDecodingError {
                try ensureStillMounted(
                    volume: volume,
                    mountPath: mountPath,
                    folderID: folderID,
                    mountResolver: mountResolver
                )
                return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
            }
        case .unsupported:
            return ResolvedMedia(kind: .unsupported, metadata: .unsupported)
        }
    }

    /// A decode failure is only treated as an unsupported-file fallback when
    /// the volume is still mounted at the same path; otherwise it may be a
    /// disconnect and must interrupt the job instead of persisting a false
    /// unsupported item.
    private static func ensureStillMounted(
        volume: Volume,
        mountPath: String,
        folderID: Int64,
        mountResolver: any VolumeMountResolver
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
