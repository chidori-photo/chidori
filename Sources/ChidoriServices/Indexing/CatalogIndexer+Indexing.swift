import ChidoriDomain

/// Index-job folder traversal and metadata batching for `CatalogIndexer`.
extension CatalogIndexer {
    func indexFolderContents(
        folder: Folder,
        job: IndexJob,
        connection: RunConnection,
        run: RunToken
    ) async throws -> FolderIndexResult {
        // It reads everything in a new folder anyway, so a job doesn't look for other names.
        let comparison = try await listAndCompare(folder, looksForNewNames: false, connection: connection, run: run)
        if !comparison.unreadableFiles.isEmpty {
            try await requireConnection(connection, after: folder)
        }

        var discoveredFolders: [Folder] = []
        _ = try saveSubfolders(in: comparison, of: folder, run: run) { _, known in
            // Newly discovered descendants are immediately part of this job's
            // scope and must start as indexing so completion can succeed. Only
            // an automatic job leaves out known folders that aren't chosen.
            !job.isAutomatic || known?.isChosen ?? true ? .indexJob : .other
        } use: { subfolder, _ in
            discoveredFolders.append(subfolder)
        }

        var files = comparison.listedFiles.makeIterator()
        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        // Files are stored in entry order: batches and IDs don't depend on
        // which read was fastest.
        try await readFiles(atMost: { reader.maxReads }, connection: connection, run: run) { _ in
            files.next().map { listed in
                let decision = comparison.decision(about: listed)
                return FileToRead(
                    listed: listed,
                    folder: folder,
                    readsMedia: true,
                    readsFingerprint: decision.needsFingerprint,
                    context: decision
                )
            }
        } use: { file, reading in
            guard let outcome = file.context.outcome(of: reading) else {
                return
            }
            drafts.append(try MediaItemDraft(
                file.listed, as: reading, owner: outcome.owner, in: folder, dateAdded: clock.nowMilliseconds()
            ))
            if drafts.count >= batchSize {
                try save(drafts, using: currentWriter(for: run))
                reportStored(drafts, run: run)
                mediaCount += drafts.count
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty {
            try save(drafts, using: currentWriter(for: run))
            reportStored(drafts, run: run)
            mediaCount += drafts.count
        }

        // Looked up only now, because the connection check can read one of the
        // files that were just read.
        let gone = try await confirm(
            comparison.absence,
            in: folder,
            connection: connection,
            run: run
        )
        try currentWriter(for: run).markMediaItemsMissing(ids: gone.items.map(\.id))
        var missingFolderIDs: Set<Int64> = []
        for subfolder in gone.folders {
            missingFolderIDs.formUnion(try await markMissing(subfolder, run: run))
        }
        return FolderIndexResult(
            mediaCount: mediaCount,
            discoveredFolders: discoveredFolders,
            missingFolderIDs: missingFolderIDs
        )
    }
}
