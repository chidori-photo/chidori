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
    /// - the twins of missing photos with a label or keywords. Such a photo may be in the
    ///   place of one of them.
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
        let present = try await annotatedItemIDs(in: folders.map(\.id), areMissing: false, run: run)
        for batch in batches(of: present, size: Self.twinSearchSize) {
            try await giveWay(run)
            toRead.formUnion(try store.itemIDsWithTwins(among: batch, includingCopies: false))
        }
        let missing = try await annotatedItemIDs(in: folderIDs, areMissing: true, run: run)
        for batch in batches(of: missing, size: Self.twinSearchSize) {
            try await giveWay(run)
            toRead.formUnion(try store.presentTwinIDs(ofMissingItems: batch, limit: .max))
        }
        rescan.startReadingTwins(
            ScheduledRescan.Twins(folderIDs: folderIDs, toRead: toRead, followedIDs: Set(missing))
        )
    }

    /// Returns the photos with a label or keywords that went missing during this check, and
    /// whose twins weren't read because of that yet.
    func itemsToFollow(_ rescan: ScheduledRescan, run: RunToken) async throws -> [Int64] {
        guard let twins = rescan.twins else {
            return []
        }
        return try await annotatedItemIDs(in: twins.folderIDs, areMissing: true, run: run)
            .filter { !twins.followedIDs.contains($0) }
    }

    private func annotatedItemIDs(
        in folderIDs: [Int64], areMissing: Bool, run: RunToken
    ) async throws -> [Int64] {
        var ids: [Int64] = []
        // As many folders at once as in `fingerprintAnnotatedItems`.
        for start in stride(from: 0, to: folderIDs.count, by: 50) {
            try await giveWay(run)
            ids += try store.annotatedItemIDsWithFingerprint(
                inFolders: Array(folderIDs[start..<min(start + 50, folderIDs.count)]), areMissing: areMissing
            )
        }
        return ids
    }

    func batches(of ids: [Int64], size: Int) -> [[Int64]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }
}
