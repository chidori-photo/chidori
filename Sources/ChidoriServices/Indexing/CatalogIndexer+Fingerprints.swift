import ChidoriDomain

/// Fingerprints for photos that hold something the user added (decision 0017,
/// section 8). Only with a fingerprint can that follow the photo when it moves.
extension CatalogIndexer {
    // MARK: - Right after the user added something

    /// Reads the fingerprints of those items that have none yet, in the background.
    /// Returns before anything is read.
    ///
    /// Call it after the user gave photos something, such as a color label. It
    /// ignores items that are missing or have a fingerprint. An item that already
    /// waits isn't read twice.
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

    /// Ends early if the volume is gone or too many files in a row can't be read.
    private func readWaitingFingerprints() async throws {
        // Only looked up if there is something to read.
        var connection: RunConnection?
        var failuresInARow = 0
        while !itemsToFingerprint.isEmpty {
            let ids = Array(itemsToFingerprint.prefix(batchSize))
            for item in try store.mediaItems(ids: ids) where !item.isMissing && item.contentFingerprint == nil {
                let current: RunConnection
                if let connection {
                    current = connection
                } else {
                    current = try await connectToRoot()
                    connection = current
                }
                guard let fingerprint = try await readFingerprint(of: item, connection: current) else {
                    failuresInARow += 1
                    guard failuresInARow < Self.maxFailuresInARow else {
                        return
                    }
                    continue
                }
                failuresInARow = 0
                try saveFingerprint(fingerprint, of: item)
            }
            // Not before they were read, so that labeling them again changes nothing.
            itemsToFingerprint.subtract(ids)
        }
    }

    // MARK: - In a scheduled rescan

    /// Reads the fingerprints of labeled items in these folders before the rescan
    /// uses up its hashing limit for others. After giving way, it goes on with those
    /// that still have none and weren't tried yet.
    ///
    /// It doesn't look for changes. If another file is there by now, the item gets no
    /// fingerprint, and the check of its folder finds that out.
    func fingerprintLabeledItems(
        in folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        // In parts, so that a call that waits for this actor gets its turn soon.
        for start in stride(from: 0, to: folders.count, by: 200) {
            try await giveWay(run)
            let ids = try store.labeledItemIDsWithoutFingerprint(
                inFolders: folders[start..<min(start + 200, folders.count)].map(\.id)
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
        let file = FileEntry(
            name: item.displayName, kind: .regularFile, fileSize: item.fileSize, modifiedAt: item.modifiedAt
        )
        return try await read(
            ListedEntry(entry: file, path: item.path, otherName: item.otherName),
            in: folder,
            connection: connection,
            readsMedia: false,
            readsFingerprint: true
        ).fingerprint
    }
}
