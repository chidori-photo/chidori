import ChidoriDomain

/// Index-job folder traversal and metadata batching for `CatalogIndexer`.
extension CatalogIndexer {
    func indexFolderContents(
        folder: Folder,
        entries: [FileEntry],
        connection: RunConnection,
        run: RunToken
    ) async throws -> FolderIndexResult {
        let volume = connection.volume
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
            let child = try currentWriter(for: run).upsertFolder(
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
                absolutePath: Self.absolutePath(
                    mountPath: connection.mount.path,
                    relative: relativePath
                )
            )
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        var readFile: RelativePath?
        // Bound in-flight metadata reads and the number resolved before a batch
        // flush. Results are reassembled in entry order so drafts, random keys
        // and batch boundaries stay deterministic.
        let chunkLimit = max(1, min(metadataConcurrency, batchSize))
        let decoder = self.decoder
        var workIndex = 0
        while workIndex < mediaWork.count {
            try Task.checkCancellation()
            let end = min(workIndex + chunkLimit, mediaWork.count)
            let chunk = Array(mediaWork[workIndex..<end])
            // Child failures are returned as outcomes instead of throwing out
            // of the group, so successful entries before a failure can still
            // fill and flush a batch in entry order like serial indexing.
            let outcomes: [(Int, Result<ResolvedMedia?, any Error>)] = await withTaskGroup(
                of: (Int, Result<ResolvedMedia?, any Error>).self
            ) { group in
                for (offset, work) in chunk.enumerated() {
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            let media = try await Self.readMedia(
                                entryName: work.entry.name,
                                absolutePath: work.absolutePath,
                                decoder: decoder
                            )
                            return (offset, .success(media))
                        } catch {
                            return (offset, .failure(error))
                        }
                    }
                }
                var results: [(Int, Result<ResolvedMedia?, any Error>)] = []
                results.reserveCapacity(chunk.count)
                for await result in group {
                    results.append(result)
                }
                return results.sorted { $0.0 < $1.0 }
            }
            // A decoder may ignore cancellation while a synchronous read is in
            // flight; check before reassembling/flushing so a paused job never
            // marks the current folder indexed afterwards. A newer run may also
            // have taken over during the read.
            try checkCanContinue(run)
            // One check after the reads covers every undecodable file of the
            // chunk.
            var isConnectionChecked = false
            for (offset, outcome) in outcomes {
                try Task.checkCancellation()
                let work = chunk[offset]
                let media: ResolvedMedia
                if let resolved = try outcome.get() {
                    media = resolved
                    // Only a file that was read and isn't empty can later show
                    // whether the NAS still answers.
                    if resolved.kind != .unsupported, (work.entry.fileSize ?? 0) > 0 {
                        readFile = work.relativePath
                    }
                } else {
                    if !isConnectionChecked {
                        try await requireConnection(connection, after: folder)
                        try checkCanContinue(run)
                        isConnectionChecked = true
                    }
                    media = .unsupported
                }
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
                    try currentWriter(for: run).upsertMediaItems(drafts)
                    mediaCount += drafts.count
                    drafts.removeAll(keepingCapacity: true)
                }
            }
            workIndex = end
        }
        if !drafts.isEmpty {
            try currentWriter(for: run).upsertMediaItems(drafts)
            mediaCount += drafts.count
        }
        return FolderIndexResult(
            mediaCount: mediaCount,
            discoveredFolders: discoveredFolders,
            readFile: readFile
        )
    }
}
