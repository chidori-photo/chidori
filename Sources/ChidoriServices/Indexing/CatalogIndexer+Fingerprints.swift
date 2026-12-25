import ChidoriDomain

/// Fingerprints for photos that hold something the user added (decision 0017,
/// section 8). Only with a fingerprint can that follow the photo when it moves.
extension CatalogIndexer {
    // MARK: - Right after the user added something

    /// Reads the fingerprints of those items that have none yet, in the background.
    /// Returns before anything is read.
    ///
    /// Those with a twin are read once more. The user means the file that they saw, and it can
    /// be another photo than the catalog knows there (`readFile`).
    ///
    /// `UndoableChanges` has it called after the user gave photos something, such as a color
    /// label or a keyword. It ignores items that are missing or have nothing to read. An item
    /// that already waits isn't read twice, but one that gets something while it is read is
    /// looked at again.
    ///
    /// It goes on beside index jobs and rescans and needs no `RunToken`, because the
    /// catalog compares the item in the transaction that saves the fingerprint. It
    /// reads one file at a time, so it takes at most one of the turns of `reader`.
    ///
    /// Nobody is told if this fails, and nothing is tried again: the next scheduled
    /// rescan finds what has no fingerprint, also after quitting.
    public func readFingerprints(ofItems itemIDs: [Int64]) {
        itemsToFingerprint.formUnion(itemIDs)
        guard fingerprintTask == nil, !itemsToFingerprint.isEmpty else {
            return
        }
        // The task belongs to this actor too, so it can't end before it is stored.
        fingerprintTask = Task(priority: .utility) {
            try? await readWaitingFingerprints()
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
        while !itemsToFingerprint.isEmpty {
            let ids = Array(itemsToFingerprint.prefix(batchSize))
            let items = try itemsToRead(among: store.mediaItems(ids: ids), writer: writerWithoutRun)
            itemsToFingerprint.subtract(Set(ids).subtracting(items.map(\.id)))
            for id in items.map(\.id) {
                // Before it is looked up, so that nothing the user does from now on is lost.
                itemsToFingerprint.remove(id)
                guard let item = try itemsToRead(among: store.mediaItems(ids: [id]), writer: writerWithoutRun).first else {
                    continue
                }
                let current: RunConnection
                if let connection {
                    current = connection
                } else {
                    current = try await connectToRoot()
                    connection = current
                }
                // One that can't be read says nothing about the others, because the
                // NAS has just answered.
                let result = try await readFile(
                    of: item, connection: current, countRead: {}, writer: { writerWithoutRun }
                )
                if case .otherPhoto(let id) = result {
                    var changes = ScheduledRescan.Changes()
                    changes.add(item, isNow: id)
                    try await readCopies(ofItem: id, connection: current, changes: &changes)
                    sendFoundPhotos.yield(changes)
                }
            }
        }
    }

    /// An item has just taken the photo in its place, or got it as a new item. The catalog still
    /// has that photo in its old place, too, although another one is there by now. As long as
    /// both seem to be copies, nobody would notice if they changed places again. So the other
    /// one is read now. If that fails, the next check does it (`lookUpPresentItems`).
    private func readCopies(
        ofItem itemID: Int64, connection: RunConnection, changes: inout ScheduledRescan.Changes
    ) async throws {
        guard let item = try store.mediaItems(ids: [itemID]).first, let fingerprint = item.contentFingerprint else {
            return
        }
        let copies = try store.presentItems(
            fileSize: item.fileSize, fingerprints: [fingerprint], afterID: 0, limit: batchSize
        )
        for copy in copies
        where copy.id != item.id && KnownFile(copy).isSameFile(size: item.fileSize, modifiedAt: item.modifiedAt) {
            let result = try await readFile(
                of: copy, connection: connection, countRead: {}, writer: { writerWithoutRun }
            )
            if case .otherPhoto(let id) = result {
                changes.add(copy, isNow: id)
            }
        }
    }

    // MARK: - In a scheduled rescan

    /// Reads the files of items with a label or keywords that have no fingerprint, or got
    /// something since they were last read, before the rescan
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
            let ids = try store.annotatedItemIDsToRead(
                inFolders: folders[start..<min(start + 50, folders.count)].map(\.id)
            )
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                let items = try store.mediaItems(ids: Array(ids[start..<min(start + batchSize, ids.count)]))
                for item in try itemsToRead(among: items, writer: currentWriter(for: run))
                where !rescan.failedPaths.contains(item.path.canonicalKey) {
                    try checkCanContinue(run)
                    try rescan.countHashAttempt()
                    let result = try await readFile(
                        of: item,
                        connection: connection,
                        countRead: { rescan.countRead() },
                        writer: { try currentWriter(for: run) }
                    )
                    switch result {
                    case .failed: rescan.recordHashFailure(of: item.path.canonicalKey)
                    case .samePhoto: rescan.recordRead(ofTwin: item.id)
                    // It is read with its folder.
                    case .changedMeanwhile: break
                    case .otherPhoto(let id):
                        rescan.recordRead(ofTwin: id)
                        rescan.changes.add(item, isNow: id)
                    }
                }
            }
        }
    }

    // MARK: - Both

    /// Leaves out what needn't be read: missing items, and those with a fingerprint unless
    /// they got something since they were last read. Of these, the ones without a twin are
    /// marked as read, because no other photo can be in their places unnoticed.
    private func itemsToRead(among items: [MediaItem], writer: any CatalogWriter) throws -> [MediaItem] {
        let present = items.filter { !$0.isMissing }
        let unread = present.filter { $0.contentFingerprint != nil && $0.unreadChange != nil && $0.isAnnotated }
        var twinIDs: Set<Int64> = []
        if !unread.isEmpty {
            twinIDs = try store.itemIDsWithTwins(among: unread.map(\.id), includingCopies: false)
            let others = unread.filter { !twinIDs.contains($0.id) }
            if !others.isEmpty {
                try writer.confirmFingerprints(of: others)
            }
        }
        return present.filter { $0.contentFingerprint == nil || twinIDs.contains($0.id) }
    }

    private enum FileResult {
        /// It changed or can't be read, so nothing is known.
        case failed
        case samePhoto
        /// The user changed what the item has while the file was read, or it left its place.
        case changedMeanwhile
        /// Another photo was there. This item has the file now.
        case otherPhoto(itemID: Int64)
    }

    /// Reads an item's file, if it is still the one the catalog knows, and saves which photo it
    /// is. Throws if the volume is gone.
    ///
    /// If it is another photo than the item had, what the user gave the item since it was last
    /// read is for that one (`CatalogWriter.replacePhoto`).
    ///
    /// - Parameters:
    ///   - countRead: Called before the file is read a second time.
    ///   - writer: Asked again for each write.
    private func readFile(
        of item: MediaItem,
        connection: RunConnection,
        countRead: () -> Void,
        writer: () throws -> any CatalogWriter
    ) async throws -> FileResult {
        guard let folder = try store.folder(id: item.folderID) else {
            return .failed
        }
        let listed = ListedFile(
            path: item.path, otherName: item.otherName, fileSize: item.fileSize, modifiedAt: item.modifiedAt
        )
        var reading = try await read(
            listed, in: folder, connection: connection, readsMedia: false, readsFingerprint: true
        )
        if KnownFile(item).hasOtherFingerprint(than: reading.fingerprint) {
            // Its details have to be of the same file, so the fingerprint is read once more
            // after them.
            countRead()
            reading = try await read(
                listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true
            )
        }
        guard let fingerprint = reading.fingerprint else {
            return .failed
        }
        guard KnownFile(item).hasOtherFingerprint(than: fingerprint) else {
            _ = try writer().saveFingerprint(fingerprint, of: item)
            return .samePhoto
        }
        await forgetPictures(item)
        let draft = try draft(for: listed, as: reading, owner: item, in: folder)
        return try writer().replacePhoto(of: item, with: draft).map { .otherPhoto(itemID: $0) } ?? .changedMeanwhile
    }
}
