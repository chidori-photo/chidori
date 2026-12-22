import ChidoriDomain

/// How much hashing one scheduled rescan has done and when it has to stop.
private struct RescanPass {
    let limit: Int
    private(set) var hashAttempts = 0

    var reachedLimit: Bool {
        hashAttempts >= limit
    }

    mutating func countHashAttempt() {
        hashAttempts += 1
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
    let randomKey: RandomKey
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
        let connection: RunConnection
        let result: FolderRescan
        do {
            connection = try await connectToRoot()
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
                    try currentWriter(for: run).recordScheduledRescan(
                        volumeID: connection.volume.id,
                        at: clock.nowMilliseconds()
                    )
                }
                return RescanReport(
                    folderID: folder.id,
                    addedItemCount: 0,
                    updatedItemCount: 0,
                    newlyMissingItemCount: 0,
                    adoptedRenameMoveCount: 0,
                    addedSubfolderCount: 0,
                    updatedSubfolderCount: 0,
                    missingSubfolderCount: 0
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
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is RescanHashingLimitReached {
            try checkCanContinue(run)
            if policy == .scheduled {
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        }
        return result.report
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
                try currentWriter(for: run).recordScheduledRescan(
                    volumeID: connection.volume.id,
                    at: clock.nowMilliseconds()
                )
            }
        } catch is RescanHashingLimitReached {
            if policy == .scheduled {
                try checkCanContinue(run)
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
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds()
            )
        } catch is RescanHashingLimitReached {
            try checkCanContinue(run)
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
                    let needsHash = existing == nil || existing?.contentFingerprint == nil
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
                    pass.countHashAttempt()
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
                            pendingDrafts.append(try MediaItemDraft(
                                volumeID: volume.id,
                                folderID: folder.id,
                                kind: resolved.kind,
                                path: disk.path,
                                randomKey: existing.randomKey,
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
                                randomKey: existing.randomKey,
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
                        let randomKey = randomGenerator.nextRandomKey()
                        let dateAdded = clock.nowMilliseconds()
                        let draft = try MediaItemDraft(
                            volumeID: volume.id,
                            folderID: folder.id,
                            kind: resolved.kind,
                            path: disk.path,
                            randomKey: randomKey,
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
                            randomKey: randomKey,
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

        var matches: [RenameMoveMatch] = []
        if isHashing, !missingItems.isEmpty {
            var newPathCandidates: [NewPathCandidate] = []
            for disk in comparison.listedFiles {
                let key = disk.path.canonicalKey
                let existing = existingByKey[key]
                guard existing == nil || existing?.isProvisional == true else {
                    continue
                }
                let fingerprint: ContentFingerprint?
                if let computed = diskFingerprints[key] {
                    fingerprint = computed
                } else if let existing, existing.isProvisional,
                          existing.fileSize == disk.fileSize,
                          existing.modifiedAt == disk.modifiedAt {
                    // A stopped pass saved this provisional item with its
                    // fingerprint; compare it without hashing it again.
                    fingerprint = existing.contentFingerprint
                } else {
                    fingerprint = nil
                }
                newPathCandidates.append(try NewPathCandidate(
                    path: disk.path,
                    fileSize: disk.fileSize,
                    fingerprint: fingerprint
                ))
            }
            matches = try RenameMoveMatcher.match(
                missingItems: missingItems.values.map { item in
                    try MissingMediaCandidate(
                        itemID: item.id,
                        fileSize: item.fileSize,
                        fingerprint: item.contentFingerprint
                    )
                },
                newPaths: newPathCandidates
            )
        }
        var matchedItemByNewKey: [String: MediaItem] = [:]
        var matchedProvisionalIDByNewKey: [String: Int64] = [:]
        var matchedItemIDs: Set<Int64> = []
        for match in matches {
            guard let item = missingItems[match.itemID] else {
                throw CatalogError.invalidStoredData
            }
            let key = match.newPath.canonicalKey
            matchedItemByNewKey[key] = item
            matchedItemIDs.insert(match.itemID)
            if let existingAtNewPath = existingByKey[key] {
                guard existingAtNewPath.isProvisional else {
                    throw CatalogError.invalidStoredData
                }
                matchedProvisionalIDByNewKey[key] = existingAtNewPath.id
            }
        }

        var drafts: [MediaItemDraft] = []
        drafts.reserveCapacity(min(batchSize, 1024))
        var adoptions: [RenameMoveAdoption] = []
        adoptions.reserveCapacity(matches.count)
        var added = 0
        var updated = 0
        var adopted = 0
        for disk in comparison.listedFiles {
            try checkCanContinue(run)
            let key = disk.path.canonicalKey
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
            if let matched = matchedItemByNewKey[key] {
                let resolved = try await resolveMedia(
                    entryName: disk.entry.name,
                    absolutePath: absolutePath,
                    folder: folder,
                    connection: connection
                )
                let candidate = try MediaItem(
                    id: matched.id,
                    volumeID: matched.volumeID,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    randomKey: matched.randomKey,
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: matched.dateAdded,
                    contentFingerprint: matched.contentFingerprint,
                    otherName: disk.otherName
                )
                adoptions.append(RenameMoveAdoption(
                    item: candidate,
                    removeProvisionalID: matchedProvisionalIDByNewKey[key]
                ))
                adopted += 1
                continue
            }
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
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: resolved.kind,
                        path: disk.path,
                        randomKey: existing.randomKey,
                        metadata: resolved.metadata,
                        fileSize: disk.fileSize,
                        modifiedAt: disk.modifiedAt,
                        dateAdded: existing.dateAdded,
                        contentFingerprint: diskFingerprints[key],
                        isProvisional: existing.isProvisional && diskFingerprints[key] == nil,
                        otherName: disk.otherName
                    ))
                    updated += 1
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
                        drafts.append(try MediaItemDraft(
                            unchanged: existing,
                            path: disk.path,
                            otherName: disk.otherName,
                            contentFingerprint: savedFingerprint
                        ))
                    }
                    if isRenamed {
                        updated += 1
                    }
                }
            } else {
                let resolved: ResolvedMedia
                let randomKey: RandomKey
                let dateAdded: Int64
                if let prepared = preparedNewByKey[key] {
                    resolved = prepared.resolved
                    randomKey = prepared.randomKey
                    dateAdded = prepared.dateAdded
                } else {
                    resolved = try await resolveMedia(
                        entryName: disk.entry.name,
                        absolutePath: absolutePath,
                        folder: folder,
                        connection: connection
                    )
                    randomKey = randomGenerator.nextRandomKey()
                    dateAdded = clock.nowMilliseconds()
                }
                drafts.append(try MediaItemDraft(
                    volumeID: volume.id,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    randomKey: randomKey,
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: dateAdded,
                    contentFingerprint: diskFingerprints[key],
                    isProvisional: policy == .folderOpen || diskFingerprints[key] == nil,
                    otherName: disk.otherName
                ))
                added += 1
            }
            if drafts.count >= batchSize {
                try currentWriter(for: run).upsertMediaItems(drafts)
                drafts.removeAll(keepingCapacity: true)
            }
        }
        if !drafts.isEmpty {
            try currentWriter(for: run).upsertMediaItems(drafts)
        }
        // Mark absent items missing and reconcile matched renames/moves in one
        // transaction so a failure cannot leave a matched item half-adopted.
        // Replaced items became missing with the upserts above.
        if !confirmedIDs.isEmpty || !adoptions.isEmpty {
            _ = try currentWriter(for: run).applyRenameMoveAdoptions(
                markingMissingIDs: confirmedIDs.sorted(),
                adoptions: adoptions
            )
        }
        let report = RescanReport(
            folderID: folder.id,
            addedItemCount: added,
            updatedItemCount: updated,
            newlyMissingItemCount: newlyMissingIDs.subtracting(matchedItemIDs).count,
            adoptedRenameMoveCount: adopted,
            addedSubfolderCount: addedSubfolders,
            updatedSubfolderCount: updatedSubfolders,
            missingSubfolderCount: gone.folders.count
        )
        return FolderRescan(report: report, returnedFolders: returnedFolders)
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
