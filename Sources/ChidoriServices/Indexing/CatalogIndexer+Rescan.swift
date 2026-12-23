import ChidoriDomain

/// How much hashing one scheduled rescan has done and when it has to stop.
struct RescanPass {
    let limit: Int
    private(set) var hashAttempts = 0
    /// Paths whose hashing was tried in this pass, including failed attempts.
    /// An unhashed provisional item that was tried doesn't hold up matching.
    private(set) var attemptedPaths: Set<String> = []

    var reachedLimit: Bool {
        hashAttempts >= limit
    }

    mutating func countHashAttempt(pathKey: String) {
        hashAttempts += 1
        attemptedPaths.insert(pathKey)
    }
}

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
        var pass = RescanPass(limit: rescanHashingLimit)
        var summaries: [MoveMatchSummary] = []
        let connection: RunConnection
        do {
            connection = try await connectToRoot()
            if policy == .scheduled {
                summaries.append(try await matchAcrossLibrary(
                    connection: connection,
                    run: run,
                    pass: pass
                ))
                try checkCanContinue(run)
            }
        } catch is CancellationError {
            if policy == .folderOpen, currentRun == run {
                _ = try? currentWriter(for: run).markFolderStale(folderID: folder.id)
            }
            throw CancellationError()
        } catch {
            let writer = try currentWriter(for: run)
            do {
                _ = try writer.markFolderStale(folderID: folder.id)
            } catch {
                throw IndexingError.staleUpdateFailed
            }
            throw error
        }
        let result: FolderRescan
        do {
            do {
                result = try await rescanFolderContents(
                    folder: folder,
                    connection: connection,
                    policy: policy,
                    run: run,
                    pass: &pass
                )
            } catch is RescanHashingLimitReached {
                try checkCanContinue(run)
                if policy == .scheduled {
                    summaries.append(try await matchAcrossLibrary(
                        connection: connection,
                        run: run,
                        pass: pass
                    ))
                    try currentWriter(for: run).recordScheduledRescan(
                        volumeID: connection.volume.id,
                        at: clock.nowMilliseconds()
                    )
                }
                return adjustedReport(
                    RescanReport(
                        folderID: folder.id,
                        addedItemCount: 0,
                        updatedItemCount: 0,
                        newlyMissingItemCount: 0,
                        adoptedRenameMoveCount: 0,
                        addedSubfolderCount: 0,
                        updatedSubfolderCount: 0,
                        missingSubfolderCount: 0
                    ),
                    folderID: folder.id,
                    addedKeys: [],
                    newlyMissingIDs: [],
                    summaries: summaries
                )
            }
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
        do {
            try await bringUpToDate(
                result.returnedFolders,
                connection: connection,
                policy: policy,
                run: run,
                pass: &pass
            )
            try checkCanContinue(run)
            if policy == .scheduled {
                summaries.append(try await matchAcrossLibrary(
                    connection: connection,
                    run: run,
                    pass: pass
                ))
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is RescanHashingLimitReached {
            try checkCanContinue(run)
            if policy == .scheduled {
                summaries.append(try await matchAcrossLibrary(
                    connection: connection,
                    run: run,
                    pass: pass
                ))
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        }
        return adjustedReport(
            result.report,
            folderID: folder.id,
            addedKeys: result.addedKeys,
            newlyMissingIDs: result.newlyMissingIDs,
            summaries: summaries
        )
    }

    /// Adjusts a folder rescan report for identities that whole-library
    /// matching adopted or swapped during the same scheduled rescan.
    private func adjustedReport(
        _ report: RescanReport,
        folderID: Int64,
        addedKeys: Set<String>,
        newlyMissingIDs: Set<Int64>,
        summaries: [MoveMatchSummary]
    ) -> RescanReport {
        guard !report.isFolderMissing else {
            return report
        }
        var added = report.addedItemCount
        var missing = report.newlyMissingItemCount
        var adopted = report.adoptedRenameMoveCount
        for summary in summaries {
            for (key, destination) in summary.destinationFolderByProvisionalKey
            where destination == folderID {
                if addedKeys.contains(key) {
                    added -= 1
                }
                adopted += 1
            }
            for (itemID, original) in summary.originalFolderByItemID
            where original == folderID && newlyMissingIDs.contains(itemID) {
                missing -= 1
            }
        }
        return RescanReport(
            folderID: report.folderID,
            addedItemCount: max(0, added),
            updatedItemCount: report.updatedItemCount,
            newlyMissingItemCount: max(0, missing),
            adoptedRenameMoveCount: adopted,
            addedSubfolderCount: report.addedSubfolderCount,
            updatedSubfolderCount: report.updatedSubfolderCount,
            missingSubfolderCount: report.missingSubfolderCount
        )
    }

    /// Looks for the missing folders on the NAS again, and rescans folders that
    /// are `stale`. Call it once at the start of every scheduled rescan of the
    /// library.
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
    public func rescanMissingAndStaleFolders(policy: RescanPolicy = .scheduled) async throws {
        try Task.checkCancellation()
        let folders = try store.folders()
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        // The root folder has no parent. `map` and `??` then give false.
        let reachable = folders.filter { !($0.parentID.map(missingIDs.contains) ?? false) }
        let missing = reachable.filter(\.isMissing)
        let waiting = try foldersWaitingForActiveJob()
        let stale = reachable.filter { folder in
            !folder.isMissing
                && folder.indexState == .stale
                && folder.lastCheckedAt != nil
                && folder.failure == nil
                && !waiting.contains(folder.id)
        }
        guard !missing.isEmpty || !stale.isEmpty else {
            return
        }
        let run = try beginRescan()
        defer { endRun(run) }
        let connection = try await connectToRoot()
        var pass = RescanPass(limit: rescanHashingLimit)
        if policy == .scheduled {
            _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
            try checkCanContinue(run)
        }
        do {
            let returned = try await findAgain(missing, connection: connection, run: run)
            try await bringUpToDate(
                stale + returned,
                connection: connection,
                policy: policy,
                run: run,
                pass: &pass
            )
            if policy == .scheduled {
                _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
                try checkCanContinue(run)
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is RescanHashingLimitReached {
            if policy == .scheduled {
                try checkCanContinue(run)
                _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        }
    }

    /// Rescans all indexed folders and stale folders that can be checked again,
    /// oldest check first, within one hashing allowance. Used by the app's
    /// scheduled rescans (#112).
    ///
    /// Reaching the hashing limit ends the pass like finishing it and saves the
    /// time. Stopping or losing the token to a newer run ends it without saving
    /// the time and without marking a folder stale.
    public func rescanScheduledFolders() async throws {
        try Task.checkCancellation()
        let folders = try store.folders()
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        // The root folder has no parent. `map` and `??` then give false.
        let reachable = folders.filter { !($0.parentID.map(missingIDs.contains) ?? false) }
        let missing = reachable.filter(\.isMissing)
        let waiting = try foldersWaitingForActiveJob()
        let stale = reachable.filter { folder in
            !folder.isMissing
                && folder.indexState == .stale
                && folder.lastCheckedAt != nil
                && folder.failure == nil
                && !waiting.contains(folder.id)
        }
        let indexed = reachable.filter { folder in
            !folder.isMissing
                && folder.indexState == .indexed
                && !waiting.contains(folder.id)
        }
        let run = try beginRescan()
        defer { endRun(run) }
        let connection = try await connectToRoot()
        var pass = RescanPass(limit: rescanHashingLimit)
        _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
        try checkCanContinue(run)
        do {
            let returned = try await findAgain(missing, connection: connection, run: run)
            try await bringUpToDate(
                stale + returned + indexed,
                connection: connection,
                policy: .scheduled,
                run: run,
                pass: &pass,
                oldestFirst: true
            )
            try checkCanContinue(run)
            _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds()
            )
        } catch is RescanHashingLimitReached {
            try checkCanContinue(run)
            _ = try await matchAcrossLibrary(connection: connection, run: run, pass: pass)
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds()
            )
        } catch is CancellationError {
            throw CancellationError()
        }
    }

    /// The folders that the active index job will index when it starts or is
    /// resumed. A rescan must not mark them `indexed`: the job would then skip
    /// them, but only an index job reads every file again.
    ///
    /// Without a job it doesn't read the folders, because a rescan asks again
    /// whenever missing folders came back, which can be thousands of times.
    private func foldersWaitingForActiveJob() throws -> Set<Int64> {
        guard let job = try store.activeIndexJob() else {
            return []
        }
        return try job.folderIDsToResume(in: store.folders())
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
        pass: inout RescanPass,
        oldestFirst: Bool = false
    ) async throws {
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
        var waiting = try foldersWaitingForActiveJob()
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
                let returned = try await findAgain(missing, connection: connection, run: run)
                let new = returned.filter { queuedIDs.insert($0.id).inserted }
                if !new.isEmpty {
                    worklist += new
                    if oldestFirst {
                        Self.sortOldestCheckLast(&worklist)
                    }
                    waiting = try foldersWaitingForActiveJob()
                }
                continue
            }
            do {
                let result = try await rescanFolderContents(
                    folder: folder,
                    connection: connection,
                    policy: policy,
                    run: run,
                    pass: &pass
                )
                try checkCanContinue(run)
                if !result.report.isFolderMissing {
                    _ = try currentWriter(for: run).recordFolderCheck(
                        folderID: folder.id,
                        // Opening a folder doesn't count as a complete check.
                        checkedAt: policy == .scheduled ? clock.nowMilliseconds() : lastCheckedAt
                    )
                }
                let new = result.returnedFolders.filter { queuedIDs.insert($0.id).inserted }
                if !new.isEmpty {
                    worklist += new
                    if oldestFirst {
                        Self.sortOldestCheckLast(&worklist)
                    }
                    waiting = try foldersWaitingForActiveJob()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch is RescanHashingLimitReached {
                throw RescanHashingLimitReached()
            } catch {
                if folder.indexState == .indexed {
                    _ = try? currentWriter(for: run).markFolderStale(folderID: folder.id)
                }
                if FolderFailure(indexingError: error) != nil {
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
        pass: inout RescanPass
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
            if existing == nil {
                addedSubfolders += 1
            } else {
                updatedSubfolders += 1
            }
            if existing?.isMissing == true {
                returnedFolders.append(subfolder)
            }
        }
        updatedSubfolders += try forgetSecondNames(notIn: comparison, run: run)

        let gone = try await confirm(
            comparison.absence,
            in: folder,
            connection: connection,
            run: run
        )
        for subfolder in gone.folders {
            _ = try currentWriter(for: run).markFolderMissing(folderID: subfolder.id)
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
        var missingItems: [Int64: MediaItem] = [:]
        var replacedIDs: Set<Int64> = []
        for item in comparison.items where !ownerIDs.contains(item.id) {
            if !item.isMissing, existingByKey[item.path.canonicalKey] != nil {
                replacedIDs.insert(item.id)
            }
            if item.isMissing || confirmedIDs.contains(item.id) || replacedIDs.contains(item.id) {
                missingItems[item.id] = item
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
                    let fileChanged = existing.map {
                        $0.isMissing
                            || $0.fileSize != disk.fileSize
                            || $0.modifiedAt != disk.modifiedAt
                    } ?? true
                    // A changed file that remembered an earlier fingerprint
                    // must be hashed again, so that its own fingerprint coming
                    // back is noticed and the memory is forgotten.
                    let needsHash = existing == nil
                        || existing?.contentFingerprint == nil
                        || (existing?.replacedFingerprint != nil && fileChanged)
                    guard needsHash else {
                        continue
                    }
                    // The allowance is checked before another attempt, so a
                    // folder whose last needed file is the 50,000th completes.
                    if pass.reachedLimit {
                        try savePreparedDrafts(
                            &pendingDrafts,
                            newItems: &preparedNewByKey,
                            run: run
                        )
                        throw RescanHashingLimitReached()
                    }
                    pass.countHashAttempt(pathKey: key)
                    let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
                    guard let fingerprint = try await rescanFingerprint(
                        atPath: absolutePath,
                        expectedSize: disk.fileSize,
                        folder: folder,
                        connection: connection
                    ) else {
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
                            let replaced = Self.replacedFingerprintForUpdate(
                                existing: existing,
                                kind: resolved.kind,
                                newCaptureDate: Self.captureDate(of: resolved.metadata),
                                ownFingerprint: fingerprint,
                                unchangedFile: !fileChanged
                            )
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
                                otherName: disk.otherName,
                                replacedFingerprint: replaced,
                                colorLabel: existing.colorLabel
                            ))
                        } else if existing.isProvisional {
                            // Keep it provisional until matching has compared
                            // it; adoption removes that provisional item.
                            let replaced = Self.replacedFingerprintForUpdate(
                                existing: existing,
                                kind: existing.kind,
                                newCaptureDate: existing.captureDate,
                                ownFingerprint: fingerprint,
                                unchangedFile: true
                            )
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
                                isProvisional: existing.fileSize > 0,
                                otherName: disk.otherName,
                                replacedFingerprint: replaced,
                                colorLabel: existing.colorLabel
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
                            isProvisional: disk.fileSize > 0,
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
        let adopted = 0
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
                    let replaced = Self.replacedFingerprintForUpdate(
                        existing: existing,
                        kind: resolved.kind,
                        newCaptureDate: Self.captureDate(of: resolved.metadata),
                        ownFingerprint: newFingerprint ?? (changed ? nil : existing.contentFingerprint),
                        unchangedFile: !changed
                    )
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
                        otherName: disk.otherName,
                        replacedFingerprint: replaced,
                        colorLabel: existing.colorLabel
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
                    let replaced = Self.replacedFingerprintForUpdate(
                        existing: existing,
                        kind: existing.kind,
                        newCaptureDate: existing.captureDate,
                        ownFingerprint: savedFingerprint,
                        unchangedFile: true
                    )
                    if isRenamed || clearsProvisional || replaced != existing.replacedFingerprint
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
                                isProvisional: existing.fileSize > 0,
                                otherName: disk.otherName,
                                replacedFingerprint: replaced,
                                colorLabel: existing.colorLabel
                            ))
                        } else {
                            drafts.append(try MediaItemDraft(
                                unchanged: existing,
                                path: disk.path,
                                otherName: disk.otherName,
                                contentFingerprint: savedFingerprint,
                                replacedFingerprint: replaced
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
                    // Every new non-empty item stays provisional until
                    // whole-library matching has compared it. Empty files
                    // are never provisional.
                    isProvisional: disk.fileSize > 0,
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
            adoptedRenameMoveCount: adopted,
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

    /// The capture date stored in technical metadata, or nil when unavailable.
    static func captureDate(of metadata: TechnicalMetadata) -> Int64? {
        switch metadata {
        case .photo(let photo): return photo.captureDate
        case .video(let video): return video.captureDate
        case .unsupported: return nil
        }
    }

    /// Decides whether an updated item remembers its earlier fingerprint.
    ///
    /// A labeled item whose file changed to another capture date may be a
    /// different photo under a repeated camera name, so the earlier
    /// fingerprint is kept. Its first earlier fingerprint stays through
    /// several replacements. When the item's own file has that fingerprint
    /// again, the memory is forgotten (decision 0017).
    static func replacedFingerprintForUpdate(
        existing: MediaItem,
        kind: MediaKind,
        newCaptureDate: Int64?,
        ownFingerprint: ContentFingerprint?,
        unchangedFile: Bool
    ) -> ContentFingerprint? {
        var replaced = existing.replacedFingerprint
        if !unchangedFile,
           !existing.isMissing,
           existing.colorLabel != nil,
           existing.kind == kind,
           let oldCapture = existing.captureDate,
           let newCapture = newCaptureDate,
           oldCapture != newCapture,
           let oldFingerprint = existing.contentFingerprint,
           replaced == nil {
            replaced = oldFingerprint
        }
        if let replaced, let ownFingerprint, ownFingerprint == replaced {
            return nil
        }
        return replaced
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
