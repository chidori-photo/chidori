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
                foundBy: isInScope ? .indexJob : .other
            )
            discoveredFolders.append(child)
        }
        _ = try forgetSecondNames(notIn: comparison, run: run)

        var files = comparison.listedFiles.makeIterator()
        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var mediaCount = 0
        // Files are stored in entry order: batches and IDs don't depend on
        // which read was fastest.
        try await readFiles(atMost: { reader.maxReads }, connection: connection, run: run) { _ in
            files.next().map { listed in
                FileToRead(
                    listed: listed,
                    folder: folder,
                    readsMedia: true,
                    readsFingerprint: comparison.needsFingerprint(listed),
                    context: ()
                )
            }
        } use: { file, reading in
            if reading.fingerprint == nil,
               comparison.isInDoubt(file.listed, as: comparison.item(for: file.listed)) {
                return
            }
            drafts.append(try MediaItemDraft(
                file.listed,
                as: reading,
                owner: comparison.item(for: file.listed, fingerprint: reading.fingerprint),
                in: folder,
                dateAdded: clock.nowMilliseconds()
            ))
            if drafts.count >= batchSize {
                try currentWriter(for: run).upsertMediaItems(drafts)
                reportStored(drafts, run: run)
                mediaCount += drafts.count
                drafts.removeAll(keepingCapacity: true)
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
            connection: connection,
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
            missingFolderIDs: missingFolderIDs
        )
    }
}
