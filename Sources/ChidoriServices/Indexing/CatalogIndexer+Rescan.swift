import ChidoriDomain

/// Folder rescanning and external-change reconciliation for `CatalogIndexer`.
extension CatalogIndexer {
    /// Rescans one folder for external additions, changes, restores, missing files and newly
    /// discovered child folders. It is `indexed`, or `stale` and was completely indexed
    /// before, and then becomes `indexed` again.
    ///
    /// Folder-open rescans call the content hasher only for the few labeled photos
    /// whose file changed, so browsing does not block on sampled NAS reads; scheduled rescans backfill quick fingerprints
    /// and auto-adopt unambiguous one-to-one renames or moves. They also read
    /// photos and videos again that are stored as unsupported. If the folder itself can't be
    /// read, it becomes `stale` and keeps its items. An outage, being canceled and
    /// anything else that isn't about the folder leave its state alone (decision 0017).
    /// While an index job runs, it throws `CatalogError.indexJobAlreadyActive` and changes
    /// nothing. A stale folder that waits for a paused job is refused like one that was never
    /// indexed.
    ///
    /// If the folder itself is gone, it is marked missing and the report says so.
    /// Missing subfolders that are listed again come back, and those that were
    /// completely indexed before are rescanned as well, unless they wait for the
    /// active index job.
    ///
    /// Without ffprobe, new and changed videos are saved as unsupported. If there were
    /// any, this throws `IndexingError.imageDecoderUnavailable` once everything is done,
    /// and the folder stays indexed.
    public func rescanFolder(
        _ folderID: Int64,
        policy: RescanPolicy = .folderOpen
    ) async throws -> RescanReport {
        try Task.checkCancellation()
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        guard folder.canBeRescanned, let lastCheckedAt = folder.lastCheckedAt,
              try folder.indexState == .indexed || !store.foldersWaitingForActiveJob().contains(folder.id) else {
            throw CatalogError.indexStateConflict(
                folderID: folder.id,
                expected: .indexed,
                actual: folder.indexState
            )
        }
        let run = try beginRescan()
        defer { endRun(run) }
        // Only a rescan of the whole library has a hashing limit. This one also reads the
        // fingerprints that are missing in the folder.
        var rescan = ScheduledRescan(hashingLimit: .max)
        let connection: RunConnection
        let result: FolderRescan
        do {
            connection = try await connectToRoot()
            if policy == .scheduled {
                try await findTwins(in: [folder], missingIn: [folder.id], run: run, rescan: &rescan)
            }
            result = try await rescanFolderContents(
                folder: folder,
                connection: connection,
                policy: policy,
                run: run,
                rescan: &rescan
            )
            try checkCanContinue(run)
            if policy == .scheduled, !result.report.isFolderMissing {
                _ = try await fingerprint(
                    store.itemIDsWithoutFingerprint(inFolders: [folder.id]),
                    in: [folder.id], connection: connection, run: run, rescan: &rescan
                )
            }
            if policy == .scheduled || folder.indexState == .stale, !result.report.isFolderMissing {
                _ = try currentWriter(for: run).recordFolderCheck(
                    folderID: folder.id,
                    // Opening a folder doesn't count as a complete check.
                    checkedAt: policy == .scheduled ? clock.nowMilliseconds() : lastCheckedAt
                )
            }
        } catch {
            // After losing its token, this rescan's error no longer matters,
            // and a newer run may be working on the folder.
            let writer = try currentWriter(for: run)
            if folder.indexState == .indexed, FolderFailure(indexingError: error) != nil {
                do {
                    _ = try writer.markFolderStale(folderID: folder.id)
                } catch {
                    throw IndexingError.staleUpdateFailed
                }
            }
            throw error
        }
        // This folder is done, so a failure in one below doesn't concern it.
        try await bringUpToDate(
            result.returnedFolders,
            connection: connection,
            policy: policy,
            run: run,
            rescan: &rescan
        )
        var report = result.report
        if policy == .scheduled {
            let summary = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
            report = adjustedReport(result, for: folder.id, to: summary)
        }
        report.becameIndexed = folder.indexState == .stale && !report.isFolderMissing
        try requireFFprobe(for: rescan)
        return report
    }

    /// Adjusts a folder rescan report for identities that whole-library
    /// matching adopted during the same scheduled rescan.
    private func adjustedReport(
        _ result: FolderRescan,
        for folderID: Int64,
        to summary: MoveMatchSummary
    ) -> RescanReport {
        let report = result.report
        guard !report.isFolderMissing else {
            return report
        }
        let adoptedKeys = summary.destinationFolderByProvisionalKey.filter { $0.value == folderID }.keys
        let movedIDs = summary.originalFolderByItemID.filter { $0.value == folderID }.keys
        return RescanReport(
            folderID: report.folderID,
            addedItemCount: report.addedItemCount - result.addedKeys.intersection(adoptedKeys).count,
            updatedItemCount: report.updatedItemCount - result.updatedKeys.intersection(adoptedKeys).count,
            newlyMissingItemCount: report.newlyMissingItemCount
                - result.newlyMissingIDs.intersection(movedIDs).count,
            adoptedRenameMoveCount: adoptedKeys.count,
            addedSubfolderCount: report.addedSubfolderCount,
            updatedSubfolderCount: report.updatedSubfolderCount,
            missingSubfolderCount: report.missingSubfolderCount
        )
    }

    /// Rescans the library: looks for the missing folders on the NAS again, and
    /// then checks every indexed or `stale` folder, oldest check first.
    ///
    /// Folders inside a missing one are left out. If a missing folder is there
    /// again, it is no longer missing, it is rescanned if it was completely
    /// indexed before, and what is inside it is looked for in the same way.
    ///
    /// Folders that wait for a queued or paused index job are left to it. While an index job
    /// runs, this throws `CatalogError.indexJobAlreadyActive`.
    ///
    /// Photos with a label or keywords get their fingerprints first (`fingerprintAnnotatedItems`).
    /// Those with a twin are read again with their folder (`findTwins`). The hashing limit ends
    /// only the reading. Every folder is looked at all the same.
    ///
    /// Whole-library matching (`matchAcrossLibrary`) runs at the start, for what
    /// earlier rescans left over, and once everything else is done.
    ///
    /// Finishing saves the time. Being canceled or
    /// losing the token to a newer run throws `CancellationError`, saves no time
    /// and marks no folder stale. Call it again with the same `rescan` to go on
    /// with the folders it didn't reach. `inout` hands `rescan` back changed,
    /// also when this throws. While an index job runs, this throws
    /// `CatalogError.indexJobAlreadyActive`.
    ///
    /// If `rescan` doesn't look for changes, it only reads the photos that have no fingerprint
    /// yet (`fingerprintWhatIsLeft`), matches once at its end and saves no time.
    ///
    /// If `rescan` is about chosen folders, it looks for changes only in them and in what is inside
    /// them, and saves no time for the volume. Matching still compares with the whole library:
    /// a photo that is new here may have come from any folder, and its old place is looked up
    /// on the NAS before anything is decided (`fingerprintPossibleMovesOfChosenFolders`).
    ///
    /// Without ffprobe, it saves the videos it has to read as unsupported. If there were
    /// any, it throws `IndexingError.imageDecoderUnavailable` once everything is done, also
    /// after saving the time.
    public func rescanScheduledFolders(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        let folders = try store.folders()
        let run = try beginRescan()
        defer { endRun(run) }
        rescan.findFolders(among: folders)
        let connection = try await connectToRoot()
        try await matchLeftovers(connection: connection, run: run, rescan: &rescan)
        if rescan.looksForChanges {
            try await lookForChanges(
                in: foldersToRescan(among: folders), of: folders, connection: connection, run: run, rescan: &rescan
            )
        } else {
            try await fingerprintWhatIsLeft(of: folders, connection: connection, run: run, rescan: &rescan)
        }
        _ = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        try checkCanContinue(run)
        if rescan.folderIDs != nil {
            rescan.recordMissing(among: try store.folders(), withItems: try store.missingFolderIDsWithItems())
        }
        // A check of chosen folders says nothing about the others. So missing photos are still
        // looked for, and the next check of all folders is due when it was.
        if rescan.looksForChanges, rescan.folderIDs == nil {
            let isComplete = try await isComplete(rescan, run: run)
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds(),
                isComplete: isComplete
            )
        }
        try requireFFprobe(for: rescan)
    }

    /// The folders that a scheduled rescan may read: those that aren't missing and were
    /// completely indexed before, unless they wait for a queued or paused index job.
    ///
    /// A folder is `stale` if it couldn't be read before, or came back and wasn't rescanned yet.
    /// Looking for changes tries it again, also if an index job recorded a failure.
    private func foldersToRescan(among folders: [Folder]) throws -> [Folder] {
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        let waiting = try store.foldersWaitingForActiveJob()
        return folders.filter { folder in
            folder.canBeRescanned && !folder.isInside(missingIDs) && !waiting.contains(folder.id)
        }
    }

    /// Looks at the folders among `readable` that the check is about and isn't done with, and for
    /// missing ones. `folders` are all of the library.
    private func lookForChanges(
        in readable: [Folder],
        of folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        let known = readable.filter { rescan.covers($0.id) }
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        let missing = folders.filter { folder in
            folder.isMissing && !folder.isInside(missingIDs) && rescan.covers(folder.id)
                && !rescan.lookedUpFolderIDs.contains(folder.id)
        }
        if rescan.folderIDs != nil {
            // The catalog's answer leaves out those that count as being indexed already.
            rescan.recordWaiting(try store.foldersWaitingForActiveJob()
                .union(folders.filter { $0.indexState == .indexing }.map(\.id)))
        }
        let now = clock.nowMilliseconds()
        var toCheck = known.filter { !rescan.isDone(with: $0, at: now) }
        // It goes on with the folders also if this uses up its limit.
        _ = try await fingerprintAnnotatedItems(in: toCheck, connection: connection, run: run, rescan: &rescan)
        // A check of chosen folders saves no time of its own, so each one would read the twins of all
        // photos again that are missing elsewhere. Those are left to the daily check.
        let coveredIDs = folders.map(\.id).filter(rescan.covers)
        try await findTwins(in: toCheck, missingIn: coveredIDs, run: run, rescan: &rescan)
        if toCheck.count < known.count {
            // The check may have looked at the folder of a twin before it knew that it had to read
            // it, because its photo went missing only afterwards. Each part looks for them, because
            // the one before may have ended before it got there.
            var twinFolderIDs: Set<Int64> = []
            for batch in batches(of: rescan.twins?.toRead.sorted() ?? [], size: batchSize) {
                try await giveWay(run)
                twinFolderIDs.formUnion(try store.mediaItems(ids: batch).map(\.folderID))
            }
            twinFolderIDs.subtract(toCheck.map(\.id))
            twinFolderIDs.subtract(rescan.checkedFolderIDs)
            toCheck += known.filter { twinFolderIDs.contains($0.id) }
        }
        let returned = try await findAgain(missing, connection: connection, run: run, rescan: &rescan)
        try await bringUpToDate(
            toCheck + returned, connection: connection, policy: .scheduled, run: run, rescan: &rescan
        )
        if rescan.folderIDs == nil {
            try await fingerprintPossibleMoves(of: folders, connection: connection, run: run, rescan: &rescan)
        } else {
            try await fingerprintPossibleMovesOfChosenFolders(
                among: folders, connection: connection, run: run, rescan: &rescan
            )
        }
    }

    /// Reads what matching needs to know about the other folders after a check of chosen ones, which
    /// doesn't list those:
    ///
    /// - photos that can be in the places of twins, because a labeled one that is missing may be there;
    /// - photos without a fingerprint that have the size of one that is missing here or new here,
    ///   also if the user has seen that one already by opening its folder.
    ///   They could be the same photo, and until they are read, matching decides nothing about that
    ///   size. If there are too many, they are left to their usual turn, and so is the match.
    private func fingerprintPossibleMovesOfChosenFolders(
        among all: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        guard try await readLeftOutTwins(connection: connection, run: run, rescan: &rescan) else { return }
        let chosen = all.filter { rescan.covers($0.id) }
        let sizes = try await rescan.newFileSizes
            .union(missingSizes(in: chosen, run: run))
            .union(sizesOfOpenedPhotos(in: chosen, run: run))
        let folders = try foldersToRead(among: all, includingFailed: true)
        _ = try await fingerprintItems(
            ofSizes: sizesToReadFirst(among: sizes, in: folders, run: run), in: folders,
            connection: connection, run: run, rescan: &rescan
        )
    }

    /// The sizes of the new photos in these folders that were saved without a fingerprint when the
    /// user opened them.
    private func sizesOfOpenedPhotos(in folders: [Folder], run: RunToken) async throws -> Set<Int64> {
        guard !openedFileSizes.isEmpty else { return [] }
        var sizes: Set<Int64> = []
        for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
            try await giveWay(run)
            for ids in batches(of: try store.itemIDsWithoutFingerprint(inFolders: batch), size: batchSize) {
                try await giveWay(run)
                sizes.formUnion(try store.mediaItems(ids: ids).map(\.fileSize))
            }
        }
        return sizes.intersection(openedFileSizes)
    }

    /// Runs only what `rescanScheduledFolders` starts with, so that the caller can show what it
    /// found before the long rest: it reads the new photos of opened folders, and matches. Calling
    /// that next with the same `rescan` doesn't repeat it. It ends early in the same ways.
    public func matchLeftovers(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        guard rescan.folderIDs == nil, !rescan.hasMatchedLeftovers || !openedFileSizes.isEmpty else {
            return
        }
        let run = try beginRescan()
        defer { endRun(run) }
        try await matchLeftovers(connection: connectToRoot(), run: run, rescan: &rescan)
    }

    /// How many unread photos may have the size of a new one to be read first. Only those that this
    /// check may read count (`foldersToRead`), because others take no time. Reading them takes a
    /// minute or two. In some formats all files have the same size, and reading those would use up the
    /// limit of one check after the other, before labeled photos and twins get their turn.
    private static let maxUnreadPhotosToReadFirst = 1_000

    /// Matches what earlier checks left over, once per check and not for every part. But each part
    /// does it if a folder with new photos was opened since, unless the check is about chosen folders,
    /// which go first (`fingerprintPossibleMovesOfChosenFolders`). All photos of their sizes are read
    /// before, because they could be the same ones. If there are too many of a size, it waits for
    /// its usual turn.
    private func matchLeftovers(
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        let sizes = openedFileSizes
        guard rescan.folderIDs == nil, !rescan.hasMatchedLeftovers || !sizes.isEmpty else {
            return
        }
        let folders = try foldersToRead(among: sizes.isEmpty ? [] : store.folders())
        let areAllRead = try await fingerprintItems(
            ofSizes: sizesToReadFirst(among: sizes, in: folders, run: run), in: folders,
            connection: connection, run: run, rescan: &rescan
        )
        _ = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        // Opening another folder would have ended this run, so none of the sizes is newer.
        try checkCanContinue(run)
        rescan.hasMatchedLeftovers = true
        // What the hashing limit left comes first again in the next check.
        if areAllRead {
            openedFileSizes.subtract(sizes)
        }
    }

    /// Returns those of these sizes of which there aren't too many unread photos in `folders`.
    private func sizesToReadFirst(
        among sizes: Set<Int64>, in folders: [Folder], run: RunToken
    ) async throws -> Set<Int64> {
        let folderIDs = folders.map(\.id)
        var found: Set<Int64> = []
        for batch in batches(of: sizes.sorted(), size: 200) {
            try await giveWay(run)
            found.formUnion(try store.fileSizes(
                among: batch, ofAtMost: Self.maxUnreadPhotosToReadFirst, withoutFingerprintInFolders: folderIDs
            ))
        }
        return found
    }

    /// Starts a rescan, unless an index job is running.
    private func beginRescan() throws -> RunToken {
        if currentRun?.kind == .indexJob,
           try store.activeIndexJob()?.status == .running {
            throw CatalogError.indexJobAlreadyActive
        }
        return beginRun(.rescan)
    }

    /// Finds the volume of the root folder, which all folders are on.
    func connectToRoot() async throws -> RunConnection {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        return try await connect(to: volume, rootID: root.id)
    }

    /// Rescans folders that came back or are `stale`, and everything inside them
    /// that comes back too. Those that wait for the active index job are only
    /// found again, not rescanned.
    ///
    /// A folder that fails stays `stale`, and doesn't keep the others from being
    /// rescanned. The next scheduled rescan tries it again.
    ///
    /// Parents come before what is inside them, so no folder is rescanned twice:
    /// only the listing of its parent can still bring a folder back, and that
    /// happens before its own turn.
    func bringUpToDate(
        _ folders: [Folder],
        connection: RunConnection,
        policy: RescanPolicy,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        // A folder opened by the user has only folders that came back inside it.
        let oldestFirst = policy == .scheduled
        var worklist = folders
        if oldestFirst {
            Self.sortOldestCheckLast(&worklist, ranks: rescan.ranks)
        } else {
            // The catalog adds a parent before its subfolders, so its ID is
            // lower. `removeLast` takes folders from the end, which is why that
            // comes last.
            worklist.sort { $0.id > $1.id }
        }
        var queuedIDs = Set(worklist.map(\.id))
        // A job never covers missing folders, so this is looked up again
        // whenever some came back.
        var waiting = try store.foldersWaitingForActiveJob()
        while !worklist.isEmpty {
            let next = worklist.removeLast()
            try checkCanContinue(run)
            // Read again, because it may have gone missing with its parent.
            guard let folder = try store.folder(id: next.id), !folder.isMissing else {
                continue
            }
            guard let lastCheckedAt = folder.lastCheckedAt, !waiting.contains(folder.id) else {
                // Only an index job may index it, but folders inside it may have
                // been indexed.
                let missing = try store.childFolders(parentID: folder.id).filter(\.isMissing)
                let returned = try await findAgain(
                    missing, connection: connection, run: run, rescan: &rescan
                )
                let new = returned.filter { queuedIDs.insert($0.id).inserted }
                if !new.isEmpty {
                    worklist += new
                    if oldestFirst {
                        Self.sortOldestCheckLast(&worklist, ranks: rescan.ranks)
                    }
                    waiting = try store.foldersWaitingForActiveJob()
                }
                continue
            }
            do {
                let result = try await rescanFolderContents(
                    folder: folder,
                    connection: connection,
                    policy: policy,
                    run: run,
                    rescan: &rescan
                )
                try checkCanContinue(run)
                if !result.report.isFolderMissing {
                    _ = try currentWriter(for: run).recordFolderCheck(
                        folderID: folder.id,
                        // Opening a folder doesn't count as a complete check. Nor does it if twins
                        // are left, so the next check begins with them, also after quitting.
                        checkedAt: policy == .scheduled && !result.hasUnreadTwins
                            ? clock.nowMilliseconds() : lastCheckedAt
                    )
                }
                rescan.checkedFolderIDs.insert(folder.id)
                if result.report.itemsChanged {
                    rescan.changes.itemFolderIDs.insert(folder.id)
                }
                if folder.indexState != .indexed {
                    rescan.changes.hasFolderChanges = true
                }
                let new = result.returnedFolders.filter { queuedIDs.insert($0.id).inserted }
                if !new.isEmpty {
                    worklist += new
                    if oldestFirst {
                        Self.sortOldestCheckLast(&worklist, ranks: rescan.ranks)
                    }
                    waiting = try store.foldersWaitingForActiveJob()
                }
            } catch {
                // Without a report, some of its changes may still be saved.
                rescan.changes.itemFolderIDs.insert(folder.id)
                guard FolderFailure(indexingError: error) != nil else {
                    // An outage, for example, which says nothing about the folder.
                    throw error
                }
                if folder.indexState == .indexed {
                    _ = try? currentWriter(for: run).markFolderStale(folderID: folder.id)
                    rescan.changes.hasFolderChanges = true
                }
                rescan.checkedFolderIDs.insert(folder.id)
                rescan.record(.unreadableFolder(folder.id), in: folder.id)
            }
        }
    }

    /// Sorts so that `removeLast()` takes the folder checked longest ago first, after those that
    /// the check begins with (`ScheduledRescan.ranks`).
    private static func sortOldestCheckLast(_ folders: inout [Folder], ranks: [Int64: Int]) {
        folders.sort { lhs, rhs in
            let (leftRank, rightRank) = (ranks[lhs.id, default: 0], ranks[rhs.id, default: 0])
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            let left = lhs.lastCheckedAt ?? Int64.min
            let right = rhs.lastCheckedAt ?? Int64.min
            if left != right {
                return left > right
            }
            return lhs.id > rhs.id
        }
    }

    private struct FolderRescan {
        let report: RescanReport
        /// Subfolders that were missing and are listed again.
        var returnedFolders: [Folder] = []
        /// Paths of the items that this scan created or changed, for adjusting the
        /// report when whole-library matching replaces them right away.
        var addedKeys: Set<String> = []
        var updatedKeys: Set<String> = []
        /// Items that became missing in this scan.
        var newlyMissingIDs: Set<Int64> = []
        /// Whether a twin is left that has to be read again, for example because of the hashing limit.
        var hasUnreadTwins = false
    }

    /// What is known about a listed file before it is read.
    private struct BeforeReading: Sendable {
        /// The item it seems to belong to.
        let known: MediaItem?
        let isUnchanged: Bool
        let isInDoubt: Bool
        /// The item's ID if it is a twin that has to be read again.
        let twinID: Int64?
    }

    /// What a rescan has read in a folder and hasn't saved yet.
    private struct UnsavedFiles {
        var drafts: [MediaItemDraft] = []
        /// The sizes of those among `drafts` whose files are new or changed, if the user opened
        /// the folder or chose it to be checked.
        var newSizes: Set<Int64> = []
        /// What `drafts` mean to the user, for a check of chosen folders.
        var found: [FolderCheckFindings.Found] = []
        /// Twins that are done once `drafts` are saved. If the check ends before that, the next
        /// part has to read them again.
        var readTwinIDs: [Int64] = []
    }

    /// How whole-library matching changed identities, for rescan reports.
    struct MoveMatchSummary {
        /// Folder that received an adopted identity.
        var destinationFolderByProvisionalKey: [String: Int64] = [:]
        /// Folder of an adopted missing item.
        var originalFolderByItemID: [Int64: Int64] = [:]
    }

    private func rescanFolderContents(
        folder: Folder,
        connection: RunConnection,
        policy: RescanPolicy,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> FolderRescan {
        let volume = connection.volume
        let mountPath = connection.mount.path
        let listed: [FileEntry]
        do {
            listed = try await listEntries(of: folder, mountPath: mountPath)
        } catch where FolderFailure(indexingError: error) != nil {
            guard try await isGone(
                folder,
                afterFailedListing: error,
                connection: connection,
                run: run
            ) else {
                throw error
            }
            _ = try currentWriter(for: run).markFolderMissing(folderID: folder.id)
            rescan.changes.hasFolderChanges = true
            rescan.record(.missingFolder(folder.id), in: folder.id)
            return FolderRescan(report: RescanReport(missingFolderID: folder.id))
        }
        try Task.checkCancellation()
        let comparison = try compare(listed, with: folder)
        if !comparison.unreadableFiles.isEmpty {
            try await requireConnection(connection, after: folder)
        }

        // Register newly discovered direct child folders as notIndexed so they
        // stay honestly unindexed until a job covers them: the user's, or an
        // automatic one if this folder is chosen.
        // Known ones keep their state and take over a new spelling. Missing ones
        // come back.
        var returnedFolders: [Folder] = []
        var addedSubfolders = 0
        var updatedSubfolders = 0
        for entry in comparison.listedFolders {
            try Task.checkCancellation()
            let existing = comparison.subfolders[entry.path.canonicalKey]
            if let existing, !existing.isMissing,
               existing.isListed(as: entry.path, otherName: entry.otherName) {
                continue
            }
            let subfolder = try currentWriter(for: run).upsertFolder(
                volumeID: volume.id,
                parentID: folder.id,
                path: entry.path,
                otherName: entry.otherName,
                foundBy: .other
            )
            rescan.changes.hasFolderChanges = true
            if existing == nil {
                addedSubfolders += 1
                rescan.record(.newFolder(subfolder.id), in: folder.id)
            } else {
                updatedSubfolders += 1
            }
            if existing?.isMissing == true {
                returnedFolders.append(subfolder)
                rescan.record(.returnedFolder(subfolder.id), in: folder.id)
            }
        }
        let forgottenNames = try forgetSecondNames(notIn: comparison, run: run)
        if forgottenNames > 0 {
            rescan.changes.hasFolderChanges = true
            updatedSubfolders += forgottenNames
        }

        let gone = try await confirm(
            comparison.absence,
            in: folder,
            connection: connection,
            run: run
        )
        for subfolder in gone.folders {
            _ = try currentWriter(for: run).markFolderMissing(folderID: subfolder.id)
            rescan.changes.hasFolderChanges = true
            rescan.record(.missingFolder(subfolder.id), in: folder.id)
        }

        // If a lookup couldn't be trusted, a new file may be a renamed one whose
        // item still counts as present. Hashing waits for the next rescan then,
        // so that the new item stays provisional and can still be matched.
        let isHashing = policy == .scheduled && !gone.isUndecided
        // Move matching is not done inside one folder. The caller runs it for
        // the whole library at the start and end of a scheduled pass, or
        // around a single-folder scheduled rescan.
        var addedKeys: Set<String> = []
        var newlyMissingIDs = Set(gone.items.map(\.id))
        var updatedKeys: Set<String> = []
        var unsaved = UnsavedFiles()
        unsaved.drafts.reserveCapacity(min(batchSize, 1024))
        // `unsaved` is a parameter, because the compiler can't follow a variable that two closures share.
        func saveDrafts(_ unsaved: inout UnsavedFiles) throws {
            let batch = unsaved.drafts
            let found = unsaved.found
            let twinIDs = unsaved.readTwinIDs
            unsaved.drafts.removeAll(keepingCapacity: true)
            unsaved.found = []
            unsaved.readTwinIDs = []
            if !batch.isEmpty {
                try currentWriter(for: run).upsertMediaItems(batch)
            }
            if policy == .folderOpen {
                openedFileSizes.formUnion(unsaved.newSizes)
            } else {
                rescan.newFileSizes.formUnion(unsaved.newSizes)
            }
            for one in found { rescan.record(one, in: folder.id) }
            twinIDs.forEach { rescan.recordRead(ofTwin: $0) }
        }
        do {
            var files = comparison.listedFiles.makeIterator()
            try await readFiles(
                atMost: { reader.maxReadsOfACheck }, connection: connection, run: run
            ) { unusedCount -> FileToRead<BeforeReading>? in
                guard rescan.isLimitDecided(before: unusedCount), let disk = files.next() else { return nil }
                let known = comparison.item(for: disk)
                let isUnchanged = known.map { !$0.isMissing && disk.isFile(of: $0) } ?? false
                // A photo or video stored as unsupported may only have failed to
                // read once, for example during a NAS stall. Temporary failures
                // look the same as damaged files, so each scheduled rescan
                // tries all of them once more. Files of other types aren't read. One whose
                // ending counts as a photo only since a newer version is found here too.
                let failedBefore = policy == .scheduled && known?.kind == .unsupported
                let isInDoubt = comparison.isInDoubt(disk, as: known)
                let hasFailed = rescan.hasFailed(disk.path, size: disk.fileSize, modifiedAt: disk.modifiedAt)
                // A twin is read once, although nothing seems to have changed.
                let twinID = isHashing && isUnchanged
                    ? known.map(\.id).flatMap { rescan.twins?.toRead.contains($0) == true ? $0 : nil }
                    : nil
                let readsFingerprint: Bool
                if comparison.needsFingerprint(disk) {
                    // It may not be the labeled photo anymore. That can't wait, and it is rare.
                    readsFingerprint = !hasFailed
                    if readsFingerprint { rescan.countRead() }
                } else if twinID != nil {
                    readsFingerprint = rescan.takeHashAttempt()
                } else {
                    // Of the files that didn't change, only labeled photos. The others are read
                    // afterwards (`fingerprintWhatIsLeft`), so that they don't hold up the check.
                    let isUrgent = !isUnchanged || known?.isAnnotated == true
                    let lacksFingerprint = known?.contentFingerprint == nil || !(known.map(disk.isFile) ?? false)
                    readsFingerprint = isHashing && isUrgent && lacksFingerprint && !hasFailed
                        && rescan.takeHashAttempt()
                }
                return FileToRead(
                    listed: disk,
                    folder: folder,
                    readsMedia: !isUnchanged || failedBefore,
                    readsFingerprint: readsFingerprint,
                    ffprobe: rescan.ffprobe,
                    context: BeforeReading(
                        known: known, isUnchanged: isUnchanged, isInDoubt: isInDoubt, twinID: twinID
                    )
                )
            } use: { file, firstReading in
                let (disk, readsFingerprint) = (file.listed, file.readsFingerprint)
                let (known, isUnchanged) = (file.context.known, file.context.isUnchanged)
                let key = disk.path.canonicalKey
                var reading = firstReading
                if reading.lacksFFprobe { rescan.lacksFFprobe = true }
                if readsFingerprint, reading.fingerprint == nil {
                    rescan.recordHashFailure(of: disk.path, size: disk.fileSize, modifiedAt: disk.modifiedAt)
                }
                if isUnchanged, reading.media == nil, let known,
                   KnownFile(known).isOtherPhoto(than: reading.fingerprint) {
                    // Its item needs its details. They have to be of the same file, so the
                    // fingerprint is read once more after them.
                    rescan.countRead()
                    await forgetPictures(known)
                    reading = try await read(
                        disk, in: folder, connection: connection, readsMedia: true, readsFingerprint: true,
                        rescan: &rescan
                    )
                }
                let doneTwinID: Int64? = if let twinID = file.context.twinID {
                    readsFingerprint ? twinID : nil
                } else if isHashing, let present = comparison.presentItem(named: disk), !disk.isFile(of: present) {
                    // Another file is there, which is read because it is new.
                    present.id
                } else {
                    nil
                }
                if reading.fingerprint == nil, file.context.isInDoubt {
                    if let doneTwinID { unsaved.readTwinIDs.append(doneTwinID) }
                    return
                }
                let owner = comparison.item(for: disk, fingerprint: reading.fingerprint)
                if owner?.isMissing == true {
                    // It may be a twin in the place of a missing photo, whose twins were looked for
                    // before this one was back. So matching reads them once more.
                    rescan.twins?.followedIDs = []
                }
                let present = comparison.presentItem(named: disk)
                if let present, present.id != owner?.id, present.isAnnotated {
                    newlyMissingIDs.insert(present.id)
                }
                let isUpdated = !isUnchanged || reading.media.map { $0.kind != .unsupported } ?? false
                    || !(owner?.isListed(as: disk.path, otherName: disk.otherName) ?? false)
                // Reading a twin or a photo in doubt often only confirms what is known.
                let hasNewDetails = reading.fingerprint != nil
                    && (owner?.contentFingerprint != reading.fingerprint || owner?.modifiedAt != disk.modifiedAt)
                if isUpdated || hasNewDetails {
                    unsaved.drafts.append(try draft(for: disk, as: reading, owner: owner, in: folder))
                    if policy == .folderOpen || rescan.folderIDs != nil, !(owner.map(disk.isFile) ?? false) {
                        unsaved.newSizes.insert(disk.fileSize)
                    }
                    if isUpdated {
                        unsaved.found += FolderCheckFindings.found(at: key, replacing: present, by: owner)
                    }
                }
                if let doneTwinID { unsaved.readTwinIDs.append(doneTwinID) }
                if owner == nil {
                    addedKeys.insert(key)
                } else if isUpdated {
                    updatedKeys.insert(key)
                }
                if unsaved.drafts.count >= batchSize {
                    try saveDrafts(&unsaved)
                }
            }
            try saveDrafts(&unsaved)
        } catch {
            // What was already read is kept, while the run still owns the catalog.
            try? saveDrafts(&unsaved)
            throw error
        }
        // Absent items are marked missing in one transaction.
        try currentWriter(for: run).markMediaItemsMissing(ids: gone.items.map(\.id).sorted())
        for item in gone.items {
            rescan.record(.missing(itemID: item.id, place: item.path.canonicalKey), in: folder.id)
        }
        let report = RescanReport(
            folderID: folder.id,
            addedItemCount: addedKeys.count,
            updatedItemCount: updatedKeys.count,
            newlyMissingItemCount: newlyMissingIDs.count,
            adoptedRenameMoveCount: 0,
            addedSubfolderCount: addedSubfolders,
            updatedSubfolderCount: updatedSubfolders,
            missingSubfolderCount: gone.folders.count
        )
        return FolderRescan(
            report: report,
            returnedFolders: returnedFolders,
            addedKeys: addedKeys,
            updatedKeys: updatedKeys,
            newlyMissingIDs: newlyMissingIDs,
            hasUnreadTwins: comparison.items.contains {
                !$0.isMissing && !newlyMissingIDs.contains($0.id) && rescan.twins?.toRead.contains($0.id) == true
            }
        )
    }
}

private extension Folder {
    /// Whether the folder above it is one of these. The root folder has none.
    func isInside(_ folderIDs: Set<Int64>) -> Bool {
        parentID.map(folderIDs.contains) ?? false
    }
}
