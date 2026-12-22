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
        // Preserve provisional provenance across reindex jobs: an item created
        // by a folder-open rescans without a fingerprint must still be eligible
        // for scheduled rename/move reconciliation after its folder is reindexed.
        let existingItemsByKey = try Self.itemsByPath(store.mediaItems(inFolder: folder.id))

        let existingSubfoldersByKey = try subfoldersByPath(of: folder)

        // Both lists are sorted by name, so folder discovery and media batches
        // are deterministic even if a filesystem adapter returns unsorted
        // results.
        let listedFolders = Self.listedEntries(entries, of: .directory, in: folder) {
            existingSubfoldersByKey[$0]?.path
        }
        let listedFiles = Self.listedEntries(entries, of: .regularFile, in: folder) {
            existingItemsByKey[$0]?.path
        }

        var discoveredFolders: [Folder] = []
        for listed in listedFolders {
            try Task.checkCancellation()
            // Newly discovered descendants are immediately part of this job's
            // scope and must start as indexing so completion can succeed.
            let child = try currentWriter(for: run).upsertFolder(
                volumeID: volume.id,
                parentID: folder.id,
                path: listed.path,
                otherName: listed.otherName,
                indexState: .indexing
            )
            discoveredFolders.append(child)
        }
        _ = try forgetSecondNames(
            ofSubfolders: existingSubfoldersByKey,
            items: existingItemsByKey,
            notIn: listedFolders + listedFiles,
            run: run
        )

        let mediaWork = listedFiles.map { listed in
            MediaIndexWork(
                listed: listed,
                absolutePath: Self.absolutePath(
                    mountPath: connection.mount.path,
                    relative: listed.path
                )
            )
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        var readFile: RelativePath?
        let decoder = self.decoder
        let reader = self.reader
        // Reads end in any order. `finished` keeps those that ended before an
        // earlier file, so that files are stored in entry order: batches and
        // random keys don't depend on which read was fastest.
        var finished: [Int: Result<ResolvedMedia?, any Error>] = [:]
        var nextToRead = 0
        var nextToStore = 0
        // When the last connection check started.
        var checkedAt: ContinuousClock.Instant?
        // Throwing out of the group cancels the reads still in progress, and
        // canceled reads return at once.
        try await withThrowingTaskGroup(of: FinishedRead.self) { group in
            func startNextRead() {
                guard nextToRead < mediaWork.count else {
                    return
                }
                let index = nextToRead
                let work = mediaWork[index]
                nextToRead += 1
                // The task returns a failure instead of throwing it, so that
                // the files before it can still be stored.
                group.addTask {
                    let result: Result<ResolvedMedia?, any Error>
                    do {
                        result = .success(try await Self.readMedia(
                            entryName: work.listed.entry.name,
                            absolutePath: work.absolutePath,
                            decoder: decoder,
                            reader: reader
                        ))
                    } catch {
                        result = .failure(error)
                    }
                    return FinishedRead(index: index, result: result, endedAt: .now)
                }
            }

            for _ in 0..<reader.maxReads {
                startNextRead()
            }
            while let read = try await group.next() {
                // A newer run may have taken over during the read.
                try checkCanContinue(run)
                finished[read.index] = read.result
                switch read.result {
                case .success(nil):
                    // Start nothing new until the NAS is known to answer. One
                    // check covers every read that ended before it started.
                    if checkedAt.map({ read.endedAt >= $0 }) ?? true {
                        checkedAt = .now
                        try await requireConnection(connection, after: folder)
                    }
                    startNextRead()
                case .success:
                    startNextRead()
                case .failure:
                    // Ends the job below, once the files before it are stored.
                    break
                }

                while let result = finished.removeValue(forKey: nextToStore) {
                    let work = mediaWork[nextToStore]
                    nextToStore += 1
                    let media = try result.get() ?? .unsupported
                    // Only a file that was read and isn't empty can later show
                    // whether the NAS still answers.
                    if media.kind != .unsupported, (work.listed.entry.fileSize ?? 0) > 0 {
                        readFile = work.listed.path
                    }
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: media.kind,
                        path: work.listed.path,
                        randomKey: randomGenerator.nextRandomKey(),
                        metadata: media.metadata,
                        fileSize: max(0, work.listed.entry.fileSize ?? 0),
                        modifiedAt: work.listed.entry.modifiedAt ?? 0,
                        dateAdded: clock.nowMilliseconds(),
                        isProvisional: existingItemsByKey[work.listed.path.canonicalKey]?.isProvisional ?? false,
                        otherName: work.listed.otherName
                    ))
                    if drafts.count >= batchSize {
                        try currentWriter(for: run).upsertMediaItems(drafts)
                        mediaCount += drafts.count
                        drafts.removeAll(keepingCapacity: true)
                    }
                }
            }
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
