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
        // Only a rescan of the whole library has a hashing limit.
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
    /// A folder is `stale` if it couldn't be read before, or came back and wasn't
    /// rescanned yet. It is rescanned if it was completely indexed before, also if
    /// an index job recorded a failure. Folders that wait
    /// for a queued or paused index job are left to it. While an index job
    /// runs, this throws `CatalogError.indexJobAlreadyActive`.
    ///
    /// Photos with a label or keywords get their fingerprints first (`fingerprintAnnotatedItems`).
    /// Those with a twin are read again with their folder (`findTwins`).
    ///
    /// Whole-library matching (`matchAcrossLibrary`) runs at the start, for what
    /// earlier rescans left over, and once everything else is done.
    ///
    /// Finishing or reaching the hashing limit saves the time. Being canceled or
    /// losing the token to a newer run throws `CancellationError`, saves no time
    /// and marks no folder stale. Call it again with the same `rescan` to go on
    /// with the folders it didn't reach. `inout` hands `rescan` back changed,
    /// also when this throws.
    ///
    /// If `rescan` is only for new photos, it checks only their folders, looks for
    /// no missing ones, reads no twins again before matching and saves no time.
    ///
    /// Without ffprobe, it saves the videos it has to read as unsupported. If there were
    /// any, it throws `IndexingError.imageDecoderUnavailable` once everything is done, also
    /// after saving the time.
    public func rescanScheduledFolders(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        let folders = try store.folders()
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        // The root folder has no parent. `map` and `??` then give false.
        let reachable = folders.filter { !($0.parentID.map(missingIDs.contains) ?? false) }
        let missing = rescan.isOnlyForNewPhotos ? [] : reachable.filter { folder in
            folder.isMissing && !rescan.lookedUpFolderIDs.contains(folder.id)
        }
        let waiting = try store.foldersWaitingForActiveJob()
        let known = reachable.filter { folder in
            folder.canBeRescanned
                && !waiting.contains(folder.id)
                && rescan.folderIDs?.contains(folder.id) ?? true
                && !rescan.checkedFolderIDs.contains(folder.id)
        }
        let run = try beginRescan()
        defer { endRun(run) }
        let connection = try await connectToRoot()
        try await matchLeftovers(connection: connection, run: run, rescan: &rescan)
        do {
            // If only the matching at the end was interrupted, do just that.
            if !rescan.hasReachedLimit {
                try await fingerprintAnnotatedItems(
                    in: known, connection: connection, run: run, rescan: &rescan
                )
                if !rescan.isOnlyForNewPhotos {
                    try await findTwins(
                        in: known, missingIn: folders.map(\.id), run: run, rescan: &rescan
                    )
                }
                let returned = try await findAgain(
                    missing, connection: connection, run: run, rescan: &rescan
                )
                try await bringUpToDate(
                    known + returned,
                    connection: connection,
                    policy: .scheduled,
                    run: run,
                    rescan: &rescan
                )
            }
        } catch is RescanHashingLimitReached {
            // The next scheduled rescan hashes the rest.
            rescan.hasReachedLimit = true
        }
        _ = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        try checkCanContinue(run)
        if !rescan.isOnlyForNewPhotos {
            let isComplete = try await isComplete(rescan, run: run)
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds(),
                isComplete: isComplete
            )
        }
        try requireFFprobe(for: rescan)
    }

    /// Runs only the matching that `rescanScheduledFolders` starts with, so that the
    /// caller can show what it found before the long rest. Calling that next with
    /// the same `rescan` doesn't repeat it. It ends early in the same ways.
    public func matchLeftovers(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        guard !rescan.hasMatchedLeftovers else {
            return
        }
        let run = try beginRescan()
        defer { endRun(run) }
        try await matchLeftovers(connection: connectToRoot(), run: run, rescan: &rescan)
    }

    /// Matches what earlier checks left over, once per check and not for every part.
    private func matchLeftovers(
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        guard !rescan.hasMatchedLeftovers else {
            return
        }
        _ = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        rescan.hasMatchedLeftovers = true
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
    private func bringUpToDate(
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
            Self.sortOldestCheckLast(&worklist)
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
                        Self.sortOldestCheckLast(&worklist)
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
                        // Opening a folder doesn't count as a complete check.
                        checkedAt: policy == .scheduled
                            ? rescan.lastRescanAt ?? clock.nowMilliseconds()
                            : lastCheckedAt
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
                        Self.sortOldestCheckLast(&worklist)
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
                if let lastRescanAt = rescan.lastRescanAt, folder.failure == nil {
                    // Its photos wait for the next rescan of the library. This
                    // makes a stale folder indexed, so it is marked again. That would
                    // erase a recorded failure, which keeps its photos waiting anyway.
                    let writer = try currentWriter(for: run)
                    _ = try writer.recordFolderCheck(folderID: folder.id, checkedAt: lastRescanAt)
                    _ = try writer.markFolderStale(folderID: folder.id)
                }
            }
        }
    }

    /// Sorts so that `removeLast()` takes the folder checked longest ago first.
    private static func sortOldestCheckLast(_ folders: inout [Folder]) {
        folders.sort { lhs, rhs in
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
            } else {
                updatedSubfolders += 1
            }
            if existing?.isMissing == true {
                returnedFolders.append(subfolder)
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
        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        func saveDrafts() throws {
            let batch = drafts
            drafts.removeAll(keepingCapacity: true)
            if !batch.isEmpty {
                try currentWriter(for: run).upsertMediaItems(batch)
            }
        }
        do {
            for disk in comparison.listedFiles {
                try checkCanContinue(run)
                let key = disk.path.canonicalKey
                let known = comparison.item(for: disk)
                let isUnchanged = known.map { !$0.isMissing && disk.isFile(of: $0) } ?? false
                // A photo or video stored as unsupported may only have failed to
                // read once, for example during a NAS stall. Temporary failures
                // look the same as damaged files, so each scheduled rescan
                // tries all of them once more. Files of other types aren't read.
                let failedBefore = policy == .scheduled && known?.kind == .unsupported
                // Scheduled rescans hash whatever has no fingerprint of its file yet.
                // Every other check hashes only what may not be the labeled photo
                // anymore.
                let lacksFingerprint = known?.contentFingerprint == nil || !(known.map(disk.isFile) ?? false)
                let isInDoubt = comparison.isInDoubt(disk, as: known)
                // A twin is read once, although nothing seems to have changed.
                let twinID = isHashing && isUnchanged
                    ? known.map(\.id).flatMap { rescan.twins?.toRead.contains($0) == true ? $0 : nil }
                    : nil
                let readsFingerprint = isHashing
                    ? twinID != nil || (lacksFingerprint || isInDoubt)
                        && !((isUnchanged || isInDoubt) && rescan.failedPaths.contains(key))
                    : comparison.needsFingerprint(disk)
                if readsFingerprint {
                    // The allowance is checked before another attempt, so a
                    // folder whose last needed file is the 50,000th completes.
                    if rescan.hashAttempts >= rescan.hashingLimit {
                        try saveDrafts()
                    }
                    try rescan.countHashAttempt()
                }
                var reading = try await read(
                    disk,
                    in: folder,
                    connection: connection,
                    readsMedia: !isUnchanged || failedBefore,
                    readsFingerprint: readsFingerprint,
                    rescan: &rescan
                )
                if readsFingerprint, reading.fingerprint == nil {
                    rescan.recordHashFailure(of: key)
                }
                if let twinID {
                    rescan.recordRead(ofTwin: twinID)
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
                if reading.fingerprint == nil, isInDoubt {
                    continue
                }
                let owner = comparison.item(for: disk, fingerprint: reading.fingerprint)
                if let present = comparison.presentItem(named: disk), present.id != owner?.id,
                   present.isAnnotated {
                    newlyMissingIDs.insert(present.id)
                }
                let isUpdated = !isUnchanged || reading.media.map { $0.kind != .unsupported } ?? false
                    || !(owner?.isListed(as: disk.path, otherName: disk.otherName) ?? false)
                // Reading a twin or a photo in doubt often only confirms what is known.
                let hasNewDetails = reading.fingerprint != nil
                    && (owner?.contentFingerprint != reading.fingerprint || owner?.modifiedAt != disk.modifiedAt)
                if isUpdated || hasNewDetails {
                    drafts.append(try draft(for: disk, as: reading, owner: owner, in: folder))
                }
                if owner == nil {
                    addedKeys.insert(key)
                } else if isUpdated {
                    updatedKeys.insert(key)
                }
                if drafts.count >= batchSize {
                    try saveDrafts()
                }
            }
            try saveDrafts()
        } catch {
            // What was already read is kept, while the run still owns the catalog.
            try? saveDrafts()
            throw error
        }
        // Absent items are marked missing in one transaction.
        try currentWriter(for: run).markMediaItemsMissing(ids: gone.items.map(\.id).sorted())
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
            newlyMissingIDs: newlyMissingIDs
        )
    }
}
