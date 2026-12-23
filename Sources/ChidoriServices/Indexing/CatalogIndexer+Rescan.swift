import ChidoriDomain

/// Ends a scheduled pass that used up its hashing allowance. It is a control
/// error, caught before a folder is marked checked or saved as a failure.
private struct RescanHashingLimitReached: Error {}

/// A new file whose metadata was read and whose fingerprint was taken while a
/// scheduled rescan was hashing. Its draft stays provisional until matching has
/// compared it; on a stop it is still saved with its fingerprint.
private struct PreparedRescanItem {
    let resolved: CatalogIndexer.ResolvedMedia
    let dateAdded: Int64
    let draft: MediaItemDraft
}

/// Folder rescanning and external-change reconciliation for `CatalogIndexer`.
extension CatalogIndexer {
    /// Rescans one indexed folder for external additions, changes, restores,
    /// missing files and newly discovered child folders.
    ///
    /// Folder-open rescans never call the content hasher, so browsing does not
    /// block on sampled NAS reads; scheduled rescans backfill quick fingerprints
    /// and auto-adopt unambiguous one-to-one renames or moves. They also read
    /// photos and videos again that are stored as unsupported. Any failure after
    /// the folder is validated marks it `stale` without deleting catalog items,
    /// unless a newer run has taken over (see `CatalogIndexer`). While an index
    /// job runs, it throws `CatalogError.indexJobAlreadyActive` and changes
    /// nothing.
    ///
    /// If the folder itself is gone, it is marked missing and the report says so.
    /// Missing subfolders that are listed again come back, and those that were
    /// completely indexed before are rescanned as well, unless they wait for the
    /// active index job.
    public func rescanFolder(
        _ folderID: Int64,
        policy: RescanPolicy = .folderOpen
    ) async throws -> RescanReport {
        try Task.checkCancellation()
        guard let folder = try store.folder(id: folderID) else {
            throw CatalogError.folderNotFound(folderID)
        }
        guard folder.indexState == .indexed else {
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
            result = try await rescanFolderContents(
                folder: folder,
                connection: connection,
                policy: policy,
                run: run,
                rescan: &rescan
            )
            try checkCanContinue(run)
            if policy == .scheduled, !result.report.isFolderMissing {
                _ = try currentWriter(for: run).recordFolderCheck(
                    folderID: folder.id,
                    checkedAt: clock.nowMilliseconds()
                )
            }
        } catch is CancellationError {
            // A stopped or superseded scheduled rescan leaves the folder's
            // state alone. A canceled folder-open rescan keeps showing that the
            // folder may be out of date, unless a newer run took over.
            if policy == .folderOpen, currentRun == run {
                _ = try? currentWriter(for: run).markFolderStale(folderID: folder.id)
            }
            throw CancellationError()
        } catch {
            // After losing its token, this rescan's error no longer matters,
            // and a newer run may be working on the folder.
            let writer = try currentWriter(for: run)
            do {
                _ = try writer.markFolderStale(folderID: folder.id)
            } catch {
                throw IndexingError.staleUpdateFailed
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
        guard policy == .scheduled else {
            return result.report
        }
        return adjustedReport(
            result,
            for: folder.id,
            to: try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        )
    }

    /// Adjusts a folder rescan report for identities that whole-library
    /// matching adopted or swapped during the same scheduled rescan.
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
            updatedItemCount: report.updatedItemCount,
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
    /// A folder is `stale` if an earlier rescan of it failed or was cut off, for
    /// example right after the folder came back. It is rescanned if it was
    /// completely indexed before and has no recorded failure. Folders that wait
    /// for a queued or paused index job are left to it. While an index job
    /// runs, this throws `CatalogError.indexJobAlreadyActive`.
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
    /// no missing ones and saves no time.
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
            guard !folder.isMissing,
                  !waiting.contains(folder.id),
                  rescan.folderIDs?.contains(folder.id) ?? true,
                  !rescan.checkedFolderIDs.contains(folder.id) else {
                return false
            }
            return folder.indexState == .indexed
                || folder.indexState == .stale && folder.lastCheckedAt != nil && folder.failure == nil
        }
        let run = try beginRescan()
        defer { endRun(run) }
        let connection = try await connectToRoot()
        try await matchLeftovers(connection: connection, run: run, rescan: &rescan)
        do {
            // If only the matching at the end was interrupted, do just that.
            if !rescan.hasReachedLimit {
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
        guard !rescan.isOnlyForNewPhotos else {
            return
        }
        try currentWriter(for: run).recordScheduledRescan(
            volumeID: connection.volume.id,
            at: clock.nowMilliseconds()
        )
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
                if error is CancellationError || error is RescanHashingLimitReached {
                    throw error
                }
                if folder.indexState == .indexed {
                    _ = try? currentWriter(for: run).markFolderStale(folderID: folder.id)
                    rescan.changes.hasFolderChanges = true
                }
                if FolderFailure(indexingError: error) != nil {
                    rescan.checkedFolderIDs.insert(folder.id)
                    if let lastRescanAt = rescan.lastRescanAt {
                        // Its photos wait for the next rescan of the library. This
                        // makes a stale folder indexed, so it is marked again.
                        let writer = try currentWriter(for: run)
                        _ = try writer.recordFolderCheck(folderID: folder.id, checkedAt: lastRescanAt)
                        _ = try writer.markFolderStale(folderID: folder.id)
                    }
                    continue
                }
                throw error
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
        /// New item paths created by this scan, for adjusting the report when
        /// whole-library matching adopts them right away.
        var addedKeys: Set<String> = []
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
                indexState: .notIndexed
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

        // The item each listed file belongs to. Files without one are new.
        var existingByKey: [String: MediaItem] = [:]
        var ownerIDs: Set<Int64> = []
        for file in comparison.listedFiles {
            if let item = comparison.item(for: file) {
                existingByKey[file.path.canonicalKey] = item
                ownerIDs.insert(item.id)
            }
        }
        // Items whose file is gone: missing ones that don't come back, those
        // just confirmed, and present ones that lose their place to a missing
        // one that does.
        let confirmedIDs = Set(gone.items.map(\.id))
        var replacedIDs: Set<Int64> = []
        for item in comparison.items where !ownerIDs.contains(item.id) {
            if !item.isMissing, existingByKey[item.path.canonicalKey] != nil {
                replacedIDs.insert(item.id)
            }
        }
        let newlyMissingIDs = confirmedIDs.union(replacedIDs)

        // If a lookup couldn't be trusted, a new file may be a renamed one whose
        // item still counts as present. Hashing waits for the next rescan then,
        // so that the new item stays provisional and can still be matched.
        let isHashing = policy == .scheduled && !gone.isUndecided
        // Folder-open rescans never hash. Scheduled rescans hash every new path
        // (so future renames can match and new items are backfilled) and any
        // existing item still lacking a fingerprint.
        var diskFingerprints: [String: ContentFingerprint] = [:]
        var savedFingerprintKeys: Set<String> = []
        var resolvedMediaByKey: [String: ResolvedMedia] = [:]
        var preparedNewByKey: [String: PreparedRescanItem] = [:]
        if isHashing {
            var pendingDrafts: [MediaItemDraft] = []
            pendingDrafts.reserveCapacity(min(batchSize, 1024))
            do {
                for disk in comparison.listedFiles {
                    try checkCanContinue(run)
                    let key = disk.path.canonicalKey
                    let existing = existingByKey[key]
                    // A changed file is hashed at once, because matching has to
                    // know whether it is another photo than before.
                    let needsHash = existing.map {
                        $0.contentFingerprint == nil
                            || $0.fileSize != disk.fileSize || $0.modifiedAt != disk.modifiedAt
                    } ?? true
                    guard needsHash else {
                        continue
                    }
                    if let existing, !existing.isMissing,
                       existing.fileSize == disk.fileSize,
                       existing.modifiedAt == disk.modifiedAt,
                       rescan.failedPaths.contains(key) {
                        continue
                    }
                    // The allowance is checked before another attempt, so a
                    // folder whose last needed file is the 50,000th completes.
                    if rescan.hashAttempts >= rescan.hashingLimit {
                        try savePreparedDrafts(
                            &pendingDrafts,
                            newItems: &preparedNewByKey,
                            run: run
                        )
                        throw RescanHashingLimitReached()
                    }
                    rescan.countHashAttempt()
                    let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
                    guard let fingerprint = try await rescanFingerprint(
                        atPath: absolutePath,
                        expectedSize: disk.fileSize,
                        folder: folder,
                        connection: connection
                    ) else {
                        rescan.recordHashFailure(of: key)
                        continue
                    }
                    diskFingerprints[key] = fingerprint
                    if let existing {
                        if existing.isMissing
                            || existing.fileSize != disk.fileSize
                            || existing.modifiedAt != disk.modifiedAt {
                            let resolved = try await resolveMedia(
                                entryName: disk.entry.name,
                                absolutePath: absolutePath,
                                folder: folder,
                                connection: connection
                            )
                            resolvedMediaByKey[key] = resolved
                            pendingDrafts.append(try MediaItemDraft(
                                volumeID: volume.id,
                                folderID: folder.id,
                                kind: resolved.kind,
                                path: disk.path,
                                metadata: resolved.metadata,
                                fileSize: disk.fileSize,
                                modifiedAt: disk.modifiedAt,
                                dateAdded: existing.dateAdded,
                                contentFingerprint: fingerprint,
                                isProvisional: existing.isProvisional,
                                otherName: disk.otherName
                            ))
                        } else if existing.isProvisional {
                            // Keep it provisional until matching has compared
                            // it; adoption removes that provisional item.
                            pendingDrafts.append(try MediaItemDraft(
                                volumeID: existing.volumeID,
                                folderID: existing.folderID,
                                kind: existing.kind,
                                path: disk.path,
                                metadata: existing.metadata,
                                fileSize: existing.fileSize,
                                modifiedAt: existing.modifiedAt,
                                dateAdded: existing.dateAdded,
                                contentFingerprint: fingerprint,
                                isProvisional: true,
                                otherName: disk.otherName
                            ))
                            savedFingerprintKeys.insert(key)
                        } else {
                            pendingDrafts.append(try MediaItemDraft(
                                unchanged: existing,
                                path: disk.path,
                                otherName: disk.otherName,
                                contentFingerprint: fingerprint
                            ))
                            savedFingerprintKeys.insert(key)
                        }
                    } else {
                        let resolved = try await resolveMedia(
                            entryName: disk.entry.name,
                            absolutePath: absolutePath,
                            folder: folder,
                            connection: connection
                        )
                        let dateAdded = clock.nowMilliseconds()
                        let draft = try MediaItemDraft(
                            volumeID: volume.id,
                            folderID: folder.id,
                            kind: resolved.kind,
                            path: disk.path,
                            metadata: resolved.metadata,
                            fileSize: disk.fileSize,
                            modifiedAt: disk.modifiedAt,
                            dateAdded: dateAdded,
                            contentFingerprint: fingerprint,
                            isProvisional: true,
                            otherName: disk.otherName
                        )
                        preparedNewByKey[key] = PreparedRescanItem(
                            resolved: resolved,
                            dateAdded: dateAdded,
                            draft: draft
                        )
                    }
                    if pendingDrafts.count >= batchSize {
                        try flushIncrementalFingerprints(&pendingDrafts, run: run)
                    }
                }
                try flushIncrementalFingerprints(&pendingDrafts, run: run)
            } catch is RescanHashingLimitReached {
                throw RescanHashingLimitReached()
            } catch is CancellationError {
                // A stop keeps the hashes that were already made while the run
                // still owns the catalog.
                if currentRun == run {
                    try? savePreparedDrafts(
                        &pendingDrafts,
                        newItems: &preparedNewByKey,
                        run: run
                    )
                }
                throw CancellationError()
            } catch {
                if currentRun == run {
                    try? savePreparedDrafts(
                        &pendingDrafts,
                        newItems: &preparedNewByKey,
                        run: run
                    )
                }
                throw error
            }
        }

        // Move matching is not done inside one folder. The caller runs it for
        // the whole library at the start and end of a scheduled pass, or
        // around a single-folder scheduled rescan.
        var addedKeys: Set<String> = []
        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var added = 0
        var updated = 0
        for disk in comparison.listedFiles {
            try checkCanContinue(run)
            let key = disk.path.canonicalKey
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
            if let existing = existingByKey[key] {
                let changed = existing.isMissing
                    || existing.fileSize != disk.fileSize
                    || existing.modifiedAt != disk.modifiedAt
                // A photo or video stored as unsupported may only have failed to
                // read once, for example during a NAS stall. Temporary failures
                // look the same as damaged files, so each scheduled rescan
                // tries all of them once more. `resolveMedia` doesn't read files
                // of other types.
                let failedBefore = policy == .scheduled && existing.kind == .unsupported
                var resolved: ResolvedMedia?
                if changed || failedBefore {
                    if let cached = resolvedMediaByKey[key] {
                        resolved = cached
                    } else {
                        resolved = try await resolveMedia(
                            entryName: disk.entry.name,
                            absolutePath: absolutePath,
                            folder: folder,
                            connection: connection
                        )
                    }
                }
                if let resolved, changed || resolved.kind != .unsupported {
                    let newFingerprint = diskFingerprints[key]
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: resolved.kind,
                        path: disk.path,
                        metadata: resolved.metadata,
                        fileSize: disk.fileSize,
                        modifiedAt: disk.modifiedAt,
                        dateAdded: existing.dateAdded,
                        contentFingerprint: newFingerprint,
                        isProvisional: existing.isProvisional
                            && (newFingerprint == nil || policy == .scheduled),
                        otherName: disk.otherName
                    ))
                    let restoredSameProvisional = policy == .scheduled
                        && existing.isProvisional && existing.isMissing
                        && existing.fileSize == disk.fileSize
                        && existing.modifiedAt == disk.modifiedAt
                    if !restoredSameProvisional {
                        updated += 1
                    }
                } else {
                    let isRenamed = !existing.isListed(as: disk.path, otherName: disk.otherName)
                    // Hashed above only if the item still needed it. An item
                    // with a fingerprint is no longer provisional.
                    let fingerprint = diskFingerprints[key]
                    let clearsProvisional = policy == .scheduled
                        && existing.isProvisional
                        && (fingerprint != nil || existing.contentFingerprint != nil)
                    let savedFingerprint: ContentFingerprint?
                    if let fingerprint {
                        savedFingerprint = fingerprint
                    } else if clearsProvisional {
                        savedFingerprint = existing.contentFingerprint
                    } else {
                        savedFingerprint = nil
                    }
                    if isRenamed || clearsProvisional
                        || (fingerprint != nil && !savedFingerprintKeys.contains(key)) {
                        if existing.isProvisional, policy == .scheduled {
                            // Stay provisional until whole-library matching has
                            // compared it in this pass.
                            drafts.append(try MediaItemDraft(
                                volumeID: existing.volumeID,
                                folderID: existing.folderID,
                                kind: existing.kind,
                                path: disk.path,
                                metadata: existing.metadata,
                                fileSize: existing.fileSize,
                                modifiedAt: existing.modifiedAt,
                                dateAdded: existing.dateAdded,
                                contentFingerprint: savedFingerprint,
                                isProvisional: true,
                                otherName: disk.otherName
                            ))
                        } else {
                            drafts.append(try MediaItemDraft(
                                unchanged: existing,
                                path: disk.path,
                                otherName: disk.otherName,
                                contentFingerprint: savedFingerprint
                            ))
                        }
                    }
                    if isRenamed {
                        updated += 1
                    }
                }
            } else {
                let resolved: ResolvedMedia
                let dateAdded: Int64
                if let prepared = preparedNewByKey[key] {
                    resolved = prepared.resolved
                    dateAdded = prepared.dateAdded
                } else {
                    resolved = try await resolveMedia(
                        entryName: disk.entry.name,
                        absolutePath: absolutePath,
                        folder: folder,
                        connection: connection
                    )
                    dateAdded = clock.nowMilliseconds()
                }
                drafts.append(try MediaItemDraft(
                    volumeID: volume.id,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: dateAdded,
                    contentFingerprint: diskFingerprints[key],
                    // Every new item stays provisional until whole-library
                    // matching has compared it.
                    isProvisional: true,
                    otherName: disk.otherName
                ))
                added += 1
                addedKeys.insert(key)
            }
            if drafts.count >= batchSize {
                try currentWriter(for: run).upsertMediaItems(drafts)
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty {
            try currentWriter(for: run).upsertMediaItems(drafts)
        }
        // Absent items are marked missing in one transaction.
        if !newlyMissingIDs.isEmpty {
            _ = try currentWriter(for: run).applyRenameMoveAdoptions(
                markingMissingIDs: newlyMissingIDs.sorted(),
                adoptions: []
            )
        }
        let report = RescanReport(
            folderID: folder.id,
            addedItemCount: added,
            updatedItemCount: updated,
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
            newlyMissingIDs: newlyMissingIDs
        )
    }

    /// Writes fingerprints for items whose file didn't change in one batch.
    private func flushIncrementalFingerprints(
        _ drafts: inout [MediaItemDraft],
        run: RunToken
    ) throws {
        guard !drafts.isEmpty else {
            return
        }
        try currentWriter(for: run).upsertMediaItems(drafts)
        drafts.removeAll(keepingCapacity: true)
    }

    /// Saves pending hashes and new provisional items before a pass stops,
    /// reaches its limit or loses the volume.
    private func savePreparedDrafts(
        _ drafts: inout [MediaItemDraft],
        newItems: inout [String: PreparedRescanItem],
        run: RunToken
    ) throws {
        var all = drafts
        all.append(contentsOf: newItems.values
            .sorted { $0.draft.path.canonicalKey < $1.draft.path.canonicalKey }
            .map(\.draft))
        guard !all.isEmpty else {
            return
        }
        try currentWriter(for: run).upsertMediaItems(all)
        drafts.removeAll(keepingCapacity: true)
        newItems.removeAll(keepingCapacity: true)
    }

    /// Hashes one present path for a scheduled rescan. Cancellation and a
    /// disconnect end the rescan. If the volume is still connected, the error
    /// belongs to the file: its fingerprint stays absent, so the rescan can
    /// still record it.
    private func rescanFingerprint(
        atPath path: String,
        expectedSize: Int64,
        folder: Folder,
        connection: RunConnection
    ) async throws -> ContentFingerprint? {
        let contentHasher = self.contentHasher
        do {
            let fingerprint = try await reader.read {
                try contentHasher.quickFingerprint(atPath: path)
            }
            guard fingerprint.fileSize == expectedSize else {
                return nil
            }
            return fingerprint
        } catch is CancellationError {
            throw CancellationError()
        } catch ContentHashingError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch {
            try await requireConnection(connection, after: folder)
            return nil
        }
    }
}
