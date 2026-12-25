import ChidoriDomain

/// Fingerprints for photos that hold something the user added (decision 0017,
/// section 8). Only with a fingerprint can that follow the photo when it moves.
extension CatalogIndexer {
    // MARK: - Right after the user added something

    /// Reads the fingerprints of those items that have none yet, in the background.
    /// Returns before anything is read.
    ///
    /// Those that had no label or keyword before and have a twin are read once more, also if they
    /// have a fingerprint. The user means the file that they saw, and it can be another photo than
    /// the catalog knows there (`takePhoto`). Copies count as twins, because one of the two can
    /// have left its place since they were compared.
    ///
    /// `UndoableChanges` has it called after the user gave photos something, such as a color
    /// label or a keyword. It ignores all other items that are missing or have a fingerprint. An item
    /// that already waits isn't read twice.
    ///
    /// It goes on beside index jobs and rescans and needs no `RunToken`, because the
    /// catalog compares the item in the transaction that saves the fingerprint. It
    /// reads one file at a time, so it takes at most one of the turns of `reader`.
    ///
    /// Nobody is told if this fails, and nothing is tried again: the next scheduled
    /// rescan finds what has no fingerprint, also after quitting. A photo that couldn't be read
    /// once more is an ordinary one then: what it got belongs to the photo the catalog knows.
    public func readFingerprints(ofItems itemIDs: [Int64]) {
        itemsToFingerprint.formUnion(itemIDs)
        guard fingerprintTask == nil, !itemsToFingerprint.isEmpty else {
            return
        }
        // The task belongs to this actor too, so it can't end before it is stored.
        fingerprintTask = Task(priority: .utility) {
            try? await readWaitingFingerprints()
            writerWithoutRun.endDueReads(of: itemsToFingerprint)
            itemsToFingerprint = []
            fingerprintTask = nil
        }
    }

    /// Returns once nothing waits to be read anymore. For tests.
    func waitForFingerprints() async {
        await fingerprintTask?.value
    }

    /// Ends early if the volume is gone. A file that can't be read is skipped.
    private func readWaitingFingerprints() async throws {
        // Only looked up if there is something to read.
        var connection: RunConnection?
        // What one step of the search found, the next one last. They keep waiting until their turn.
        var idsToRead: [Int64] = []
        while true {
            // Others that wait for this actor get their turn, such as opening a folder. They and
            // the user can change everything, so nothing read from the catalog before this counts.
            await Task.yield()
            guard let id = idsToRead.popLast() else {
                guard !itemsToFingerprint.isEmpty else { return }
                idsToRead = try findItemsToRead().reversed()
                continue
            }
            guard let item = try itemToRead(id) else {
                stopWaiting(for: [id])
                continue
            }
            // Before it is read, so that nothing the user does from now on is lost.
            itemsToFingerprint.remove(id)
            defer { writerWithoutRun.endDueReads(of: [id]) }
            let current: RunConnection
            if let connection {
                current = connection
            } else {
                current = try await connectToRoot()
                connection = current
            }
            // One that can't be read says nothing about the others, because the
            // NAS has just answered.
            guard let fingerprint = try await readFingerprint(of: item, connection: current) else {
                continue
            }
            if KnownFile(item).isOtherPhoto(than: fingerprint) {
                try await takePhoto(inPlaceOf: item, connection: current)
            } else {
                _ = try writerWithoutRun.saveFingerprint(fingerprint, of: item)
            }
        }
    }

    /// How many waiting items to look through at once. `findTwins` takes twice as many, but it doesn't
    /// read their details, too. With 2,000, a step took 0.18 s in a debug build, and 0.3 s on a
    /// busy Mac. Nobody should wait for longer than 0.2 s.
    private static let waitingSearchSize = 1_000

    /// Looks through some of the waiting items, and leaves only those waiting that have to be read.
    private func findItemsToRead() throws -> [Int64] {
        let ids = Array(itemsToFingerprint.prefix(Self.waitingSearchSize))
        let dueIDs = try store.itemIDsWithDueRead(among: ids)
        let twinIDs = dueIDs.isEmpty
            ? [] : try store.itemIDsWithTwins(among: dueIDs.sorted(), includingCopies: true)
        let toRead = try store.mediaItems(ids: ids)
            .filter { !$0.isMissing && ($0.contentFingerprint == nil || twinIDs.contains($0.id)) }
            .map(\.id)
        stopWaiting(for: Set(ids).subtracting(toRead))
        return toRead
    }

    /// Returns an item as it is now that its turn has come, or nil if there is nothing to read
    /// anymore, for example because a check has read it meanwhile.
    private func itemToRead(_ id: Int64) throws -> MediaItem? {
        guard let item = try store.mediaItems(ids: [id]).first, !item.isMissing else { return nil }
        let isNeeded = try item.contentFingerprint == nil || store.itemIDsWithDueRead(among: [id]).contains(id)
        return isNeeded ? item : nil
    }

    private func stopWaiting(for ids: Set<Int64>) {
        itemsToFingerprint.subtract(ids)
        writerWithoutRun.endDueReads(of: ids)
    }

    /// Another photo is in the place of an item that has just got its first label or keyword. The
    /// user saw that one, so the item stands for it from now on, and its pictures are made anew.
    /// The catalog leaves the item as it is if it has got back something older meanwhile.
    private func takePhoto(inPlaceOf item: MediaItem, connection: RunConnection) async throws {
        guard let folder = try store.folder(id: item.folderID) else {
            return
        }
        let listed = ListedFile(
            path: item.path, otherName: item.otherName, fileSize: item.fileSize, modifiedAt: item.modifiedAt
        )
        // Its details have to be of the same file, so the fingerprint is read once more after them.
        let reading = try await read(
            listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true
        )
        guard let fingerprint = reading.fingerprint, KnownFile(item).isOtherPhoto(than: fingerprint) else {
            return
        }
        await forgetPictures(item)
        // Where the catalog had this photo until now, another one is as well.
        for other in try store.presentItems(
            fileSize: item.fileSize, fingerprints: [fingerprint], afterID: 0, limit: batchSize
        ) where KnownFile(other).isSameFile(size: item.fileSize, modifiedAt: item.modifiedAt) {
            await forgetPictures(other)
        }
        // Nothing can change between this and the write, because there is no `await`.
        guard try store.itemIDsWithDueRead(among: [item.id]).contains(item.id) else {
            return
        }
        try writerWithoutRun.upsertMediaItems([draft(for: listed, as: reading, owner: nil, in: folder)])
        var changes = ScheduledRescan.Changes()
        changes.itemFolderIDs = [folder.id]
        sendFoundPhotos.yield(changes)
    }

    // MARK: - In a scheduled rescan

    /// Reads the fingerprints of items with a label or keywords before the rescan
    /// uses up its hashing limit for others. After giving way, it goes on with those
    /// that still have none and weren't tried yet.
    ///
    /// It doesn't look for changes. If another file is there by now, the item gets no
    /// fingerprint, and the check of its folder finds that out.
    func fingerprintAnnotatedItems(
        in folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        // In small steps, so that a call that waits for this actor gets its turn soon.
        // More folders in each one don't make it faster (docs/benchmarks/keywords.md).
        for start in stride(from: 0, to: folders.count, by: 50) {
            try await giveWay(run)
            let ids = try store.annotatedItemIDsWithoutFingerprint(
                inFolders: folders[start..<min(start + 50, folders.count)].map(\.id)
            )
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                let items = try store.mediaItems(ids: Array(ids[start..<min(start + batchSize, ids.count)]))
                for item in items where !rescan.failedPaths.contains(item.path.canonicalKey) {
                    try checkCanContinue(run)
                    try rescan.countHashAttempt()
                    if let fingerprint = try await readFingerprint(of: item, connection: connection) {
                        _ = try currentWriter(for: run).saveFingerprint(fingerprint, of: item)
                    } else {
                        rescan.recordHashFailure(of: item.path.canonicalKey)
                    }
                }
            }
        }
    }

    // MARK: - Both

    /// Reads an item's file, if it is still the one the catalog knows. Returns nil if
    /// it isn't or can't be read, and throws if the volume is gone.
    private func readFingerprint(
        of item: MediaItem,
        connection: RunConnection
    ) async throws -> ContentFingerprint? {
        guard let folder = try store.folder(id: item.folderID) else {
            return nil
        }
        return try await read(
            ListedFile(
                path: item.path, otherName: item.otherName,
                fileSize: item.fileSize, modifiedAt: item.modifiedAt
            ),
            in: folder,
            connection: connection,
            readsMedia: false,
            readsFingerprint: true
        ).fingerprint
    }
}
