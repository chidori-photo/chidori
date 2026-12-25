import ChidoriDomain

/// Index-job folder traversal and metadata batching for `CatalogIndexer`.
extension CatalogIndexer {
    func indexFolderContents(
        folder: Folder,
        job: IndexJob,
        entries: [FileEntry],
        connection: RunConnection,
        run: RunToken
    ) async throws -> FolderIndexResult {
        let volume = connection.volume
        let comparison = try compare(entries, with: folder)
        if !comparison.unreadableFiles.isEmpty {
            try await requireConnection(connection, after: folder)
        }

        var discoveredFolders: [Folder] = []
        for listed in comparison.listedFolders {
            try Task.checkCancellation()
            // Newly discovered descendants are immediately part of this job's
            // scope and must start as indexing so completion can succeed. Only
            // an automatic job leaves out known folders that aren't chosen.
            let known = comparison.subfolders[listed.path.canonicalKey]
            let isInScope = !job.isAutomatic || known?.isChosen ?? true
            let child = try currentWriter(for: run).upsertFolder(
                volumeID: volume.id,
                parentID: folder.id,
                path: listed.path,
                otherName: listed.otherName,
                indexState: isInScope ? .indexing : .notIndexed
            )
            discoveredFolders.append(child)
        }
        _ = try forgetSecondNames(notIn: comparison, run: run)

        let mediaWork = comparison.listedFiles.map { listed in
            MediaIndexWork(
                listed: listed,
                absolutePath: Self.absolutePath(
                    mountPath: connection.mount.path,
                    relative: listed.path
                ),
                readsFingerprint: comparison.needsFingerprint(listed)
            )
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        var readFile: RelativePath?
        let decoder = self.decoder
        let contentHasher = self.contentHasher
        let reader = self.reader
        // Reads end in any order. `finished` keeps those that ended before an
        // earlier file, so that files are stored in entry order: batches and
        // IDs don't depend on which read was fastest.
        var finished: [Int: Result<FileReading, any Error>] = [:]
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
                    let result: Result<FileReading, any Error>
                    do {
                        result = .success(try await Self.read(
                            work.listed,
                            atPath: work.absolutePath,
                            in: folder,
                            readsMedia: true,
                            readsFingerprint: work.readsFingerprint,
                            decoder: decoder,
                            contentHasher: contentHasher,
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
                case .success(let reading) where reading.needsConnectionCheck:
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
                    let reading = try result.get()
                    // Only a file that was read and isn't empty can later show
                    // whether the NAS still answers.
                    if reading.media?.kind != .unsupported, work.listed.fileSize > 0 {
                        readFile = work.listed.path
                    }
                    if reading.fingerprint == nil,
                       comparison.isInDoubt(work.listed, as: comparison.item(for: work.listed)) {
                        continue
                    }
                    drafts.append(try draft(
                        for: work.listed,
                        as: reading,
                        owner: comparison.item(for: work.listed, fingerprint: reading.fingerprint),
                        in: folder
                    ))
                    if drafts.count >= batchSize {
                        try currentWriter(for: run).upsertMediaItems(drafts)
                        reportStored(drafts, run: run)
                        mediaCount += drafts.count
                        drafts.removeAll(keepingCapacity: true)
                    }
                }
            }
        }
        if !drafts.isEmpty {
            try currentWriter(for: run).upsertMediaItems(drafts)
            reportStored(drafts, run: run)
            mediaCount += drafts.count
        }

        // Looked up only now, because the connection check can read one of the
        // files that were just read.
        let gone = try await confirm(
            comparison.absence,
            in: folder,
            connection: connection.withReadFile(readFile ?? connection.readFile),
            run: run
        )
        try currentWriter(for: run).markMediaItemsMissing(ids: gone.items.map(\.id))
        var missingFolderIDs: Set<Int64> = []
        for subfolder in gone.folders {
            missingFolderIDs.formUnion(
                try currentWriter(for: run).markFolderMissing(folderID: subfolder.id)
            )
        }
        return FolderIndexResult(
            mediaCount: mediaCount,
            discoveredFolders: discoveredFolders,
            missingFolderIDs: missingFolderIDs,
            readFile: readFile
        )
    }
}
