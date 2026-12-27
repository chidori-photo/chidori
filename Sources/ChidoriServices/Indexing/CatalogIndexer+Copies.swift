import ChidoriDomain

/// Photos that can be copies of others are read before the rest (decision 0017, #547).
extension CatalogIndexer {
    /// How many items to look at in one step. Nobody should wait for longer than 0.1 s, also if all
    /// of them share their size. More hardly make it faster (docs/benchmarks/move-matching.md).
    static let sharedSizesStepSize = 5_000

    /// Reads the photos in `folderIDs` that have no fingerprint and share their size and dimensions
    /// with another photo, which can be anywhere. Returns false once the limit is used up, or the
    /// daily check is due.
    ///
    /// It goes through all photos in the order of their size, so copies follow each other. After
    /// giving way, the same check goes on with the size it was in (`ScheduledRescan.copySearch`).
    func fingerprintPossibleCopies(
        in folderIDs: Set<Int64>,
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Bool {
        guard case .goesOn(var last) = rescan.copySearch else { return true }
        var copies = PossibleCopies()
        repeat {
            try await giveWay(run)
            // The search takes seconds, also if it finds nothing to read.
            guard hasTimeToRead(rescan) else { return false }
            let step = try store.itemsOfSharedSizes(after: last, limit: Self.sharedSizesStepSize)
            let ids = step.items.flatMap { copies.add($0) }
            guard try await fingerprint(
                ids, in: folderIDs, connection: connection, run: run, rescan: &rescan
            ) else { return false }
            last = step.last
            // `copies` is lost when this gives way, so the size that the step ended in is
            // looked through again.
            rescan.copySearch = last.map { .goesOn(after: .beforeAll(ofSize: $0.fileSize)) } ?? .isDone
        } while last != nil
        return true
    }
}

/// Finds the items that share their size and dimensions, while it gets one after the other in the
/// order of their size. So it has to remember only what it knows about a single size, and compares
/// no item with all others of its size, of which there can be hundreds of thousands.
private struct PossibleCopies {
    private var fileSize: Int64?
    /// What items of this size look like, so far.
    private var shapes: Set<FileShape> = []
    /// Those of them of which there is only one item so far, if that has no fingerprint.
    private var firstIDs: [FileShape: Int64] = [:]

    /// Returns the items to read, now that this one is known: itself, and the first one like it.
    mutating func add(_ item: ItemOfSharedSize) -> [Int64] {
        if item.shape.fileSize != fileSize {
            self = PossibleCopies()
            fileSize = item.shape.fileSize
        }
        guard !shapes.insert(item.shape).inserted else {
            firstIDs[item.shape] = item.hasFingerprint ? nil : item.id
            return []
        }
        let first = firstIDs.removeValue(forKey: item.shape)
        return [first, item.hasFingerprint ? nil : item.id].compactMap { $0 }
    }
}
