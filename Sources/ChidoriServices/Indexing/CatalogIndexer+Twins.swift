import ChidoriDomain

/// Twins are photos with the same size and modification time, so a listing can't tell when
/// they change places. Only a fingerprint can (decision 0017, section 8; issue #513).
extension CatalogIndexer {
    /// How many photos to find the twins of at once. For each such step, SQLite goes through
    /// all photos of their sizes, and hundreds of thousands can have the same one. With 200,
    /// that took ten times as long (docs/benchmarks/move-matching.md).
    private static let twinSearchSize = 2_000

    /// Finds the photos that this check has to read again although nothing seems to have
    /// changed, unless it has done so already:
    ///
    /// - those in `folders` with a label or keywords that have a twin;
    /// - the twins of photos with a label or keywords that went missing since the last complete
    ///   check. Such a photo may be in the place of one of them.
    ///
    /// Nothing is read from the NAS here. Each photo is read with its folder, so the folders
    /// checked longest ago come first, also after quitting.
    func findTwins(
        in folders: [Folder],
        missingIn folderIDs: [Int64],
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        guard rescan.twins == nil else {
            return
        }
        var toRead: Set<Int64> = []
        let present = try await itemIDs(in: folders.map(\.id), run: run, store.annotatedItemIDsWithFingerprint)
        for batch in batches(of: present, size: Self.twinSearchSize) {
            try await giveWay(run)
            toRead.formUnion(try store.itemIDsWithTwins(among: batch, includingCopies: false))
        }
        let missing = try await itemIDs(in: folderIDs, run: run, store.missingItemIDsToFollow)
        for batch in batches(of: missing, size: Self.twinSearchSize) {
            try await giveWay(run)
            toRead.formUnion(try store.presentTwinIDs(ofMissingItems: batch, limit: .max))
        }
        rescan.twins = ScheduledRescan.Twins(folderIDs: folderIDs, toRead: toRead, followedIDs: Set(missing))
    }

    /// Returns the photos with a label or keywords that went missing during this check, and
    /// whose twins weren't read because of that yet.
    func itemsToFollow(_ rescan: ScheduledRescan, run: RunToken) async throws -> [Int64] {
        guard let twins = rescan.twins else {
            return []
        }
        return try await itemIDs(in: twins.folderIDs, run: run, store.missingItemIDsToFollow)
            .filter { !twins.followedIDs.contains($0) }
    }

    /// Whether this check has read everything it wanted to, so that no later one has to look
    /// for the photos that are missing by now.
    func isComplete(_ rescan: ScheduledRescan, run: RunToken) async throws -> Bool {
        guard !rescan.hasReachedLimit, !rescan.hasLeftOutTwins else {
            return false
        }
        // For example those in a folder that couldn't be listed. Some are gone by now.
        for batch in batches(of: rescan.twins?.toRead.sorted() ?? [], size: batchSize) {
            try await giveWay(run)
            if try store.mediaItems(ids: batch).contains(where: { !$0.isMissing }) {
                return false
            }
        }
        // Matching can still notice that a photo has left.
        return try await itemsToFollow(rescan, run: run).isEmpty
    }

    private func itemIDs(
        in folderIDs: [Int64], run: RunToken, _ read: ([Int64]) throws -> [Int64]
    ) async throws -> [Int64] {
        var ids: [Int64] = []
        for batch in batches(of: folderIDs, size: Self.folderSearchSize) {
            try await giveWay(run)
            ids += try read(batch)
        }
        return ids
    }

    func batches(of ids: [Int64], size: Int) -> [[Int64]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }
}
