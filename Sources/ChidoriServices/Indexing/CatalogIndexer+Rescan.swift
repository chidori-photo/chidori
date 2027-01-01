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
        try await noticingLostVolume { try await rescanOneFolder(folderID, policy: policy) }
    }

    private func rescanOneFolder(_ folderID: Int64, policy: RescanPolicy) async throws -> RescanReport {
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
        var result: FolderRescan
        do {
            connection = try await connectToRoot()
            if policy == .scheduled {
                try noteUnreadFolders(among: store.folders(), rescan: &rescan)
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
            if policy == .scheduled, result.state == .listed {
                _ = try await fingerprint(
                    store.itemIDsWithoutFingerprint(inFolders: [folder.id]),
                    in: [folder.id], connection: connection, run: run, rescan: &rescan
                )
            }
            // A check of all folders may leave this one out only as long as nothing is left to do in it. If
            // opening it found a change, one more may be there that only such a check sees.
            let isSettled = result.isSettled && (policy == .scheduled || !result.report.itemsChanged)
            // As it is now: with a new name, it has to be listed once more.
            let knownTime = result.folder.listedModifiedAt
            let isLeftOut = isSettled ? knownTime : nil
            if policy == .scheduled || folder.indexState == .stale || isLeftOut != knownTime,
               result.state == .listed {
                _ = try currentWriter(for: run).recordFolderCheck(
                    folderID: folder.id,
                    // Opening a folder doesn't count as a complete check.
                    checkedAt: policy == .scheduled ? clock.nowMilliseconds() : lastCheckedAt,
                    listedModifiedAt: isLeftOut
                )
            }
        } catch {
            // After losing its token, this rescan's error no longer matters,
            // and a newer run may be working on the folder.
            let writer = try currentWriter(for: run)
            let hasFailed = FolderFailure(indexingError: error) != nil
            if hasFailed { readFailures.note(folderID: folder.id, hasFailed: true) }
            if folder.indexState == .indexed, hasFailed {
                // If that can't be saved, the catalog's error says why.
                _ = try writer.markFolderStale(folderID: folder.id)
            }
            throw error
        }
        if result.state != .waiting { noteRead(folder, rescan: &rescan) }
        // This folder is done, so a failure in one below doesn't concern it.
        try await bringUpToDate(
            result.returnedFolders,
            connection: connection,
            policy: policy,
            run: run,
            rescan: &rescan
        )
        if policy == .scheduled {
            result.leaveOut(try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan))
        }
        var report = result.report
        report.becameIndexed = folder.indexState == .stale && result.state == .listed
        try requireFFprobe(for: rescan)
        return report
    }

    /// Rescans the library: looks for the missing folders on the NAS again, and
    /// then checks the indexed and `stale` folders, oldest check first. If it is about the whole library,
    /// it lists only those that seem changed, which come first (`checkChangedFolders`), and a part of the
    /// others (`FolderLook`). In chosen folders, it lists all.
    ///
    /// Folders inside a missing one are left out. If a missing folder is there
    /// again, it is no longer missing, it is rescanned if it was completely
    /// indexed before, and what is inside it is looked for in the same way.
    ///
    /// Folders that wait for a queued or paused index job are left to it. While an index job
    /// runs, this throws `CatalogError.indexJobAlreadyActive`.
    ///
    /// Photos with a label or keywords and a twin are read again (`findTwins`). Those without a fingerprint
    /// are left to reading what is left, which begins with them, except in chosen folders. The hashing
    /// limit ends only the reading. Every folder is looked at all the same.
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
        try await noticingLostVolume { try await rescanAllFolders(&rescan) }
    }

    private func rescanAllFolders(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        let run = try beginRescan()
        defer { endRun(run) }
        let connection = try await connectToRoot()
        // Before the folders are read, because it changes their paths.
        try await compareRenamedFolders(connection: connection, run: run, rescan: &rescan)
        let folders = try store.folders()
        rescan.findFolders(among: folders)
        try await matchLeftovers(among: folders, connection: connection, run: run, rescan: &rescan)
        if rescan.folderIDs != nil {
            try await checkChosenFolders(
                in: foldersToRescan(among: folders), of: folders, connection: connection, run: run, rescan: &rescan
            )
        } else if rescan.looksForChanges {
            try await checkChangedFolders(of: folders, connection: connection, run: run, rescan: &rescan)
            try await checkOtherFolders(of: folders, connection: connection, run: run, rescan: &rescan)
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
            let hasReadAll = try await isComplete(rescan, run: run)
            try currentWriter(for: run).recordScheduledRescan(
                volumeID: connection.volume.id,
                at: clock.nowMilliseconds(),
                isComplete: rescan.isDaily && hasReadAll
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

    /// Notes the folders that couldn't be read before, each time a check begins or goes on that lists only some folders
    /// or none. A labeled photo can have been moved into one of them, so a new photo like it may be only a copy
    /// (`waitsForUnknownPlace`). Not one that has held up labels until a check of all folders had tried it, and wasn't
    /// read since: that could go on for good. Nobody waits for one that is gone, or left to an index job by now.
    private func noteUnreadFolders(among folders: [Folder], rescan: inout ScheduledRescan) throws {
        let unread = try unreadFolderIDs(among: folders)
        labelsWaitingForFolders.keepOnly(unread)
        // The user may have opened the others meanwhile.
        rescan.unknownPlaces.folderIDs.formIntersection(unread)
        let tried = earlierUnknownPlaces.folderIDs.subtracting(labelsWaitingForFolders.folderIDs)
        rescan.unknownPlaces.folderIDs.formUnion(unread.subtracting(tried))
    }

    private func unreadFolderIDs(among folders: [Folder]) throws -> Set<Int64> {
        Set(try foldersToRescan(among: folders).filter { $0.indexState == .stale }.map(\.id))
    }

    /// If this folder fails again one day, that is another problem.
    func noteCanBeRead(_ folderID: Int64) {
        earlierUnknownPlaces.folderIDs.remove(folderID)
        labelsWaitingForFolders.stopWaiting(for: folderID)
    }

    /// Notes that this folder was listed, or is gone.
    private func noteRead(_ folder: Folder, rescan: inout ScheduledRescan) {
        readFailures.note(folderID: folder.id, hasFailed: false)
        rescan.checkedFolderIDs.insert(folder.id)
        rescan.unknownPlaces.folderIDs.remove(folder.id)
        noteCanBeRead(folder.id)
    }

    /// Runs only the first part of a check of all folders, so that the caller can show what it found before
    /// the long rest: after `matchLeftovers`, which asks all folders for
    /// their modification times, it lists those that seem changed, looks for missing ones, and matches. Calling
    /// `rescanScheduledFolders` next with the same `rescan` doesn't repeat it. It ends early in the same ways, and does nothing for another check.
    public func checkChangedFolders(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        // Each part of the check that comes after it reads all folders from the catalog anyway.
        guard rescan.looksForChanges, rescan.folderIDs == nil, !rescan.hasCheckedChangedFolders else { return }
        let run = try beginRescan()
        defer { endRun(run) }
        try await noticingLostVolume {
            let folders = try store.folders()
            rescan.findFolders(among: folders)
            let connection = try await connectToRoot()
            try await matchLeftovers(among: folders, connection: connection, run: run, rescan: &rescan)
            try await checkChangedFolders(of: folders, connection: connection, run: run, rescan: &rescan)
            rescan.hasCheckedChangedFolders = true
        }
    }

    /// The same as part of `rescanScheduledFolders`. `folders` are all of the library.
    private func checkChangedFolders(
        of folders: [Folder], connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws {
        let known = try foldersToRescan(among: folders)
        try await askForTimes(of: known, connection: connection, run: run, rescan: &rescan)
        rescan.folderLook.choosePart(
            of: known, lastCheckAt: try store.lastScheduledRescanAt(volumeID: connection.volume.id),
            goingOnSince: rescan.goingOnSince, at: clock.nowMilliseconds()
        )
        let toCheck = known.filter(rescan.hasToList)
        let now = clock.nowMilliseconds()
        try await findTwins(
            in: !rescan.isDaily ? toCheck : known.filter { rescan.hasToList($0) || !rescan.isDone(with: $0, at: now) },
            missingIn: folders.map(\.id), run: run, rescan: &rescan
        )
        let returned = try await findAgain(
            missingToLookUp(among: folders, rescan: rescan), connection: connection, run: run, rescan: &rescan)
        let changed = toCheck.filter { rescan.folderLook.seemsChanged($0.id) || rescan.firstFolder?.id == $0.id }
        let laterCount = toCheck.count - changed.count
        if !changed.isEmpty || !returned.isEmpty {
            try await bringUpToDate(
                changed + returned, finishedBefore: rescan.checkedFolderIDs.count, laterCount: laterCount,
                connection: connection, policy: .scheduled, run: run, rescan: &rescan
            )
        }
        // However that ended for each of them: one that couldn't be read or is gone mustn't hold up a label for
        // good. A check that ends before this goes on with those that are left, or asks all folders again.
        if rescan.hasChangedFoldersToList {
            rescan.hasChangedFoldersToList = false
            rescan.hasChangesToMatch = true
        }
        // Without other folders, that comes right after this anyway.
        guard rescan.hasChangesToMatch, laterCount > 0 else { return }
        try await fingerprintPossibleMoves(of: folders, connection: connection, run: run, rescan: &rescan)
        _ = try await matchAcrossLibrary(connection: connection, run: run, rescan: &rescan)
        rescan.hasChangesToMatch = false
    }

    /// The rest of a check of all folders: lists those that only have to be listed because nobody knows
    /// their time or because it is their turn, and reads the twins that are left.
    private func checkOtherFolders(
        of folders: [Folder], connection: RunConnection, run: RunToken, rescan: inout ScheduledRescan
    ) async throws {
        let toCheck = try foldersToRescan(among: folders).filter(rescan.hasToList)
        if !toCheck.isEmpty {
            try await bringUpToDate(
                toCheck, finishedBefore: rescan.checkedFolderIDs.count, connection: connection,
                policy: .scheduled, run: run, rescan: &rescan
            )
        }
        // However that ended for each of them, as for changed ones. Only now, and not once those that couldn't be read
        // are listed: what is new in one of them can have a copy in another folder that doesn't say its time.
        rescan.hasUnreadFoldersToList = false
        // It has tried all that it may list. What is left are folders that went missing with the one above them, or
        // that an index job has to read now.
        if !labelsWaitingForFolders.folderIDs.isEmpty {
            labelsWaitingForFolders.keepOnly(try unreadFolderIDs(among: store.folders()))
        }
        // Those in folders that it didn't list, or had listed before their photos went missing.
        _ = try await readLeftOutTwins(connection: connection, run: run, rescan: &rescan)
        try await fingerprintPossibleMoves(of: folders, connection: connection, run: run, rescan: &rescan)
    }

    /// The missing folders that this check has still to look up. Those inside another one come after it.
    private func missingToLookUp(among folders: [Folder], rescan: ScheduledRescan) -> [Folder] {
        let missingIDs = Set(folders.filter(\.isMissing).map(\.id))
        return folders.filter { folder in
            folder.isMissing && !folder.isInside(missingIDs) && rescan.covers(folder.id)
                && !rescan.lookedUpFolderIDs.contains(folder.id)
        }
    }

    /// Looks at the folders among `readable` that the check is about and isn't done with, and for
    /// missing ones. It lists all of them, because the user may know of a change that no folder's time
    /// shows. `folders` are all of the library.
    private func checkChosenFolders(
        in readable: [Folder],
        of folders: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        let known = readable.filter { rescan.covers($0.id) }
        let missing = missingToLookUp(among: folders, rescan: rescan)
        // The catalog's answer leaves out those that count as being indexed already.
        rescan.recordWaiting(try store.foldersWaitingForActiveJob()
            .union(folders.filter { $0.indexState == .indexing }.map(\.id)))
        let now = clock.nowMilliseconds()
        var toCheck = known.filter { !rescan.isDone(with: $0, at: now) }
        if !toCheck.isEmpty {
            reportCheck(.folders(finished: known.count - toCheck.count, found: known.count), run: run)
        }
        let toRead = toCheck.filter { !rescan.onlyLists($0.id) }
        // It goes on with the folders also if this uses up its limit.
        _ = try await fingerprintAnnotatedItems(in: toRead, connection: connection, run: run, rescan: &rescan)
        // A check of chosen folders saves no time of its own, so each one would read the twins of all
        // photos again that are missing elsewhere. Those are left to the daily check.
        let coveredIDs = folders.map(\.id).filter { rescan.covers($0) && !rescan.onlyLists($0) }
        try await findTwins(in: toRead, missingIn: coveredIDs, run: run, rescan: &rescan)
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
            toCheck + returned, finishedBefore: known.count - toCheck.count, connection: connection,
            policy: .scheduled, run: run, rescan: &rescan
        )
        try await fingerprintPossibleMovesOfChosenFolders(
            among: folders, connection: connection, run: run, rescan: &rescan
        )
    }

    /// Reads what matching needs to know about the other folders after a check of chosen ones, which
    /// doesn't list those:
    ///
    /// - photos that can be in the places of twins, because a labeled one that is missing may be there;
    /// - photos without a fingerprint that have the size of one that is missing here or new here,
    ///   also if the user has seen that one already by opening its folder.
    ///   They could be the same photo, and until they are read, matching decides nothing about that
    ///   size. If there are too many, they are left to their usual turn, and so is the match;
    /// - if the user wants to move the folder, all photos without a fingerprint that have the size of a
    ///   labeled one here. Each could be a copy of it.
    private func fingerprintPossibleMovesOfChosenFolders(
        among all: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        guard try await readLeftOutTwins(connection: connection, run: run, rescan: &rescan) else { return }
        let chosen = all.filter { rescan.covers($0.id) && !rescan.onlyLists($0.id) }
        let sizes = try await rescan.newFileSizes
            .union(missingSizes(in: chosen, run: run))
            .union(sizesOfOpenedPhotos(in: chosen, run: run))
        let folders = try foldersToRead(among: all, includingFailed: true)
        if rescan.readiesMove {
            let labeled = try await sizesOfLabeledPhotos(in: chosen, run: run)
            guard try await fingerprintItems(
                ofSizes: labeled, in: folders, connection: connection, run: run, rescan: &rescan
            ) else { return }
        }
        _ = try await fingerprintItems(
            ofSizes: sizesToReadFirst(among: sizes, in: folders, run: run), in: folders,
            connection: connection, run: run, rescan: &rescan
        )
    }

    private func sizesOfLabeledPhotos(in folders: [Folder], run: RunToken) async throws -> Set<Int64> {
        var sizes: Set<Int64> = []
        for batch in batches(of: folders.map(\.id), size: Self.folderSearchSize) {
            try await giveWay(run)
            for ids in batches(of: try store.annotatedItemIDsWithFingerprint(inFolders: batch), size: batchSize) {
                try await giveWay(run)
                sizes.formUnion(try store.mediaItems(ids: ids).map(\.fileSize))
            }
        }
        return sizes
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
    /// found before the long rest: it asks all folders for their times if it looks for changes in the
    /// whole library, reads the new photos of opened folders, and matches. Calling that next with the same `rescan` doesn't repeat it. It ends early in the same ways.
    public func matchLeftovers(_ rescan: inout ScheduledRescan) async throws {
        try Task.checkCancellation()
        guard rescan.folderIDs == nil, !rescan.hasMatchedLeftovers || !openedFileSizes.isEmpty else {
            return
        }
        let run = try beginRescan()
        defer { endRun(run) }
        try await noticingLostVolume {
            try await matchLeftovers(among: store.folders(), connection: connectToRoot(), run: run, rescan: &rescan)
        }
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
    /// its usual turn. `all` are the folders of the library.
    private func matchLeftovers(
        among all: [Folder],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws {
        // One of all folders tries to read each before a label moves (`hasUnreadFoldersToList`).
        if !rescan.isOfAllFolders {
            try noteUnreadFolders(among: all, rescan: &rescan)
        }
        let sizes = openedFileSizes
        guard rescan.folderIDs == nil, !rescan.hasMatchedLeftovers || !sizes.isEmpty else {
            return
        }
        if rescan.looksForChanges, !rescan.hasBegunMatching {
            // An interrupted check before this one may have looked these up long ago.
            rememberedLookups.forget()
            rescan.hasBegunMatching = true
        }
        if rescan.looksForChanges, !rescan.hasMatchedLeftovers {
            // First, because then matching needn't look up the photos in unchanged folders one by one.
            try await askForTimes(of: foldersToRescan(among: all), connection: connection, run: run, rescan: &rescan)
        }
        let folders = try foldersToRead(among: sizes.isEmpty ? [] : all)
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
    func beginRescan() throws -> RunToken {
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
    ///
    /// - Parameter finishedBefore: How many folders the check was done with before these. Nil if
    ///   they aren't what the check is about, so that nothing is reported.
    /// - Parameter laterCount: How many the check will list after these.
    /// - Parameter countsAsCheck: Whether the folders are up to date then as after any scheduled rescan.
    func bringUpToDate(
        _ folders: [Folder],
        finishedBefore: Int? = nil,
        laterCount: Int = 0,
        countsAsCheck: Bool = true,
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
        var finished = finishedBefore ?? 0
        /// Costs no time, because the numbers are known already.
        func report(in folder: RelativePath?) {
            if finishedBefore != nil {
                let found = finished + worklist.count + laterCount
                reportCheck(.folders(finished: finished, found: found), in: folder, run: run)
            }
        }
        while let next = worklist.last {
            report(in: next.path)
            worklist.removeLast()
            finished += 1
            try checkCanContinue(run)
            // Read again, because it may have gone missing with its parent.
            guard let folder = try store.folder(id: next.id), !folder.isMissing else {
                continue
            }
            let returned: [Folder]
            if let lastCheckedAt = folder.lastCheckedAt, !waiting.contains(folder.id) {
                returned = try await bringUpToDate(
                    folder, lastCheckedAt: lastCheckedAt, countsAsCheck: countsAsCheck, connection: connection,
                    policy: policy, run: run, rescan: &rescan
                )
            } else {
                // Only an index job may index it, but folders inside it may have
                // been indexed.
                let missing = try store.childFolders(parentID: folder.id).filter(\.isMissing)
                returned = try await findAgain(missing, connection: connection, run: run, rescan: &rescan)
            }
            if rescan.onlyLists(next.id) { rescan.onlyList(returned.map(\.id)) }
            let new = returned.filter { queuedIDs.insert($0.id).inserted }
            if !new.isEmpty {
                worklist += new
                if oldestFirst {
                    Self.sortOldestCheckLast(&worklist, ranks: rescan.ranks)
                }
                waiting = try store.foldersWaitingForActiveJob()
            }
        }
        report(in: nil)
    }

    /// Rescans one of these folders, and returns those inside it that came back.
    private func bringUpToDate(
        _ folder: Folder, lastCheckedAt: Int64, countsAsCheck: Bool, connection: RunConnection, policy: RescanPolicy,
        run: RunToken, rescan: inout ScheduledRescan
    ) async throws -> [Folder] {
        do {
            let result = try await rescanFolderContents(
                folder: folder, connection: connection, policy: policy, run: run, rescan: &rescan
            )
            try checkCanContinue(run)
            guard result.state != .waiting else {
                // Nothing is known about it. Not even that it can't be read, which the catalog would keep.
                rescan.checkedFolderIDs.insert(folder.id)
                rescan.record(.unreadableFolder(folder.id), in: folder.id)
                return []
            }
            if result.state == .listed {
                // Opening a folder doesn't count as a complete check. Nor does it if twins
                // are left, so the next check begins with them, also after quitting.
                let isComplete = countsAsCheck && policy == .scheduled && !result.hasUnreadTwins
                // A check of chosen folders asks for no times, but the known one stays good.
                let modifiedAt = rescan.folderIDs == nil
                    ? rescan.folderLook.timeToKeep(folder.id) : result.folder.listedModifiedAt
                _ = try currentWriter(for: run).recordFolderCheck(
                    folderID: folder.id,
                    checkedAt: isComplete ? clock.nowMilliseconds() : lastCheckedAt,
                    listedModifiedAt: isComplete && result.isSettled ? modifiedAt : nil
                )
            }
            noteRead(folder, rescan: &rescan)
            if result.report.itemsChanged {
                rescan.changes.itemFolderIDs.insert(folder.id)
            }
            if folder.indexState != .indexed {
                rescan.changes.hasFolderChanges = true
            }
            return result.returnedFolders
        } catch {
            // Without a report, some of its changes may still be saved.
            rescan.changes.itemFolderIDs.insert(folder.id)
            guard FolderFailure(indexingError: error) != nil else {
                // An outage, for example, which says nothing about the folder.
                throw error
            }
            // After losing its token, this check says nothing about the folder, because a newer run may
            // be working on it.
            let writer = try currentWriter(for: run)
            readFailures.note(folderID: folder.id, hasFailed: true)
            // At once, so that labels don't wait for good if each check is stopped later on. This check still lets
            // none move before it has listed the others (`hasUnreadFoldersToList`).
            if rescan.isOfAllFolders { labelsWaitingForFolders.stopWaiting(for: folder.id) }
            if folder.indexState == .indexed {
                // If that can't be saved, the check ends with the catalog's error. Otherwise the folder would
                // seem to be in order, and the catalog would refuse the next one too.
                _ = try writer.markFolderStale(folderID: folder.id)
                rescan.changes.hasFolderChanges = true
            }
            rescan.checkedFolderIDs.insert(folder.id)
            rescan.record(.unreadableFolder(folder.id), in: folder.id)
            return []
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

    /// What a rescan of one folder found.
    private struct FolderRescan {
        enum State {
            case listed
            /// The folder itself is gone. Then nothing else was found.
            case missing
            /// The same, but it may only have another name.
            case waiting
        }

        /// As it was when it was listed.
        let folder: Folder
        var state = State.listed
        /// Whether folders in it may only have got another name, which a check has to find out first.
        var hasFoldersThatWait = false
        /// Subfolders that were missing and are listed again.
        var returnedFolders: [Folder] = []
        var addedSubfolderCount = 0
        var updatedSubfolderCount = 0
        var missingSubfolderCount = 0
        /// Paths of the items that this scan created or changed.
        var addedKeys: Set<String> = []
        var updatedKeys: Set<String> = []
        /// Items that became missing in this scan.
        var newlyMissingIDs: Set<Int64> = []
        /// How many missing photos matching recognized in this folder.
        var adoptedCount = 0
        /// Whether a twin is left that has to be read again, for example because of the hashing limit.
        var hasUnreadTwins = false
        /// Whether everything in the folder is decided, and nothing in it is being written. Otherwise the
        /// next check has to list it again, whatever its time says.
        var isSettled = true

        var report: RescanReport {
            var report = RescanReport(
                folderID: folder.id,
                addedItemCount: addedKeys.count,
                updatedItemCount: updatedKeys.count,
                newlyMissingItemCount: newlyMissingIDs.count,
                adoptedRenameMoveCount: adoptedCount,
                addedSubfolderCount: addedSubfolderCount,
                updatedSubfolderCount: updatedSubfolderCount,
                missingSubfolderCount: missingSubfolderCount,
                isFolderMissing: state == .missing
            )
            report.waitsForNewName = state == .waiting || hasFoldersThatWait
            return report
        }

        mutating func add(_ outcome: FileDecision.Outcome, at key: String) {
            if let displaced = outcome.displaced {
                newlyMissingIDs.insert(displaced.id)
            }
            if outcome.owner == nil {
                addedKeys.insert(key)
            } else if outcome.isUpdated {
                updatedKeys.insert(key)
            }
        }

        /// Leaves out the items whose photos whole-library matching recognized right after the scan.
        mutating func leaveOut(_ matches: MoveMatchSummary) {
            // Matching can find the folder again. The report still says that it was gone.
            guard state == .listed else { return }
            let adoptedKeys = matches.destinationFolderByProvisionalKey.filter { $0.value == folder.id }.keys
            addedKeys.subtract(adoptedKeys)
            updatedKeys.subtract(adoptedKeys)
            newlyMissingIDs.subtract(matches.originalFolderByItemID.filter { $0.value == folder.id }.keys)
            adoptedCount = adoptedKeys.count
        }
    }

    /// What a rescan has read in a folder and hasn't saved yet.
    private struct UnsavedFiles {
        /// The sizes of new and changed files.
        var newSizes: Set<Int64> = []
        var drafts: [MediaItemDraft] = []
        /// What `drafts` mean to the user, for a check of chosen folders.
        var found: [FolderCheckFindings.Found] = []
        /// Twins that are done once `drafts` are saved. If the check ends before that, the next
        /// part has to read them again.
        var readTwinIDs: [Int64] = []

        mutating func note(_ outcome: FileDecision.Outcome, of file: ListedFile) {
            if outcome.isNewFile { newSizes.insert(file.fileSize) }
            if outcome.isUpdated { found += FolderCheckFindings.found(outcome, at: file.path.canonicalKey) }
        }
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
        // Its new photos wait for their fingerprints, as if the user had opened it.
        let policy = rescan.onlyLists(folder.id) ? .folderOpen : policy
        rescan.undecidedFolderIDs.remove(folder.id)
        var result = FolderRescan(folder: folder)
        let comparison: Comparison
        do {
            comparison = try await listAndCompare(
                folder, looksForNewNames: true, connection: connection, run: run)
        } catch where FolderFailure(indexingError: error) != nil {
            guard try await isGone(
                folder,
                afterFailedListing: error,
                connection: connection,
                run: run
            ) else {
                throw error
            }
            return try await rescanGoneFolder(
                folder, connection: connection, policy: policy, run: run, rescan: &rescan)
        }
        let newNames = comparison.possibleNewNames
        if newNames != nil { startWaiting(for: folder.id) }
        if !comparison.unreadableFiles.isEmpty {
            try await requireConnection(connection, after: folder)
        }

        // New direct child folders are registered as notIndexed so they
        // stay honestly unindexed until a job covers them: the user's, or an
        // automatic one if this folder is chosen. Known ones keep their state.
        let forgottenNames = try saveSubfolders(in: comparison, of: folder, run: run) { listed, known in
            guard newNames?.includesNew(listed) != true else { return nil }
            return known?.isMissing == false && known?.isListed(as: listed.path, otherName: listed.otherName) == true
                ? nil : .other
        } use: { noteSaved($0, knownAs: $1, rescan: &rescan, result: &result) }
        if forgottenNames > 0 {
            rescan.changes.hasFolderChanges = true
            result.updatedSubfolderCount += forgottenNames
        }

        var absence = comparison.absence
        // Those that may have another name are looked up once everything else in the folder is saved.
        if newNames != nil { absence.folders = [] }
        let gone = try await confirm(
            absence,
            in: folder,
            connection: connection,
            run: run,
            itemsPerStep: lookupsPerStep
        ) { items in
            try currentWriter(for: run).markMediaItemsMissing(ids: items.map(\.id).sorted())
            if !items.isEmpty { rememberedLookups.notePhotoLeft() }
            for item in items {
                rescan.record(.missing(itemID: item.id, place: item.path.canonicalKey), in: folder.id)
            }
        }
        try await markMissing(gone.folders, run: run, rescan: &rescan, result: &result)
        if gone.isUndecided || !comparison.unreadableFiles.isEmpty { result.isSettled = false }
        let now = clock.nowMilliseconds()
        if comparison.listedFiles.contains(where: { FolderLook.mayStillChange(fileModifiedAt: $0.modifiedAt, at: now) }) {
            result.isSettled = false
        }
        result.newlyMissingIDs = Set(gone.items.map(\.id))

        // Move matching is not done inside one folder. The caller runs it for
        // the whole library at the start and end of a scheduled pass, or
        // around a single-folder scheduled rescan.
        try await rescanFiles(
            of: comparison,
            in: folder,
            connection: connection,
            policy: policy,
            // If a lookup couldn't be trusted, a new file may be a renamed one whose
            // item still counts as present. Hashing waits for the next rescan then,
            // so that the new item stays provisional and can still be matched.
            isHashing: policy == .scheduled && !gone.isUndecided,
            run: run,
            rescan: &rescan,
            result: &result
        )
        result.hasUnreadTwins = comparison.items.contains {
            !$0.isMissing && !result.newlyMissingIDs.contains($0.id) && rescan.twins?.toRead.contains($0.id) == true
        }
        if let newNames {
            let renamedIDs = policy == .scheduled ? try await takeNewNames(
                newNames, in: folder, connection: connection, run: run, rescan: &rescan) : nil
            guard let renamedIDs else {
                rescan.undecidedFolderIDs.insert(folder.id)
                result.hasFoldersThatWait = true
                result.isSettled = false
                return result
            }
            let children = try store.childFolders(parentID: folder.id)
            let usedKeys = Set(children.filter { renamedIDs.contains($0.id) }.map(\.path.canonicalKey))
            result.updatedSubfolderCount += usedKeys.count
            try save(
                newNames.new.filter { !usedKeys.contains($0.path.canonicalKey) }, in: comparison, of: folder, run: run,
                foundBy: { _, _ in .other }, use: { noteSaved($0, knownAs: $1, rescan: &rescan, result: &result) })
            try await markMissing(
                newNames.gone.filter { !renamedIDs.contains($0.id) }, run: run, rescan: &rescan, result: &result)
        }
        stopWaiting(for: folder.id)
        return result
    }

    /// Notes a folder that the listing shows and that was just saved.
    /// - Parameter known: The same folder before that, if the catalog had it.
    private func noteSaved(
        _ subfolder: Folder, knownAs known: Folder?, rescan: inout ScheduledRescan, result: inout FolderRescan
    ) {
        rescan.changes.hasFolderChanges = true
        if known == nil {
            result.addedSubfolderCount += 1
            rescan.record(.newFolder(subfolder.id), in: result.folder.id)
        } else {
            result.updatedSubfolderCount += 1
        }
        if known?.isMissing == true {
            result.returnedFolders.append(subfolder)
            rescan.record(.returnedFolder(subfolder.id), in: result.folder.id)
        }
    }

    /// Marks folders missing that the listing doesn't show and that are really gone.
    private func markMissing(
        _ subfolders: [Folder], run: RunToken, rescan: inout ScheduledRescan, result: inout FolderRescan
    ) async throws {
        for subfolder in subfolders {
            _ = try await markMissing(subfolder, run: run)
            rescan.changes.hasFolderChanges = true
            rescan.record(.missingFolder(subfolder.id), in: result.folder.id)
        }
        result.missingSubfolderCount += subfolders.count
    }

    /// What becomes of a folder that can't be listed because it is gone.
    private func rescanGoneFolder(
        _ folder: Folder, connection: RunConnection, policy: RescanPolicy, run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> FolderRescan {
        var result = FolderRescan(folder: folder)
        switch try await findNewName(of: folder, connection: connection, policy: policy, run: run, rescan: &rescan) {
        case .given(let renamed):
            return try await rescanFolderContents(
                folder: renamed, connection: connection, policy: policy, run: run, rescan: &rescan)
        case .mayHaveOne:
            result.state = .waiting
            return result
        case .none:
            break
        }
        if try store.folder(id: folder.id)?.isMissing == false { _ = try await markMissing(folder, run: run) }
        rescan.changes.hasFolderChanges = true
        rescan.record(.missingFolder(folder.id), in: folder.id)
        result.state = .missing
        return result
    }

    /// Reads the listed files as far as `FileDecision` says, and saves what comes of them.
    private func rescanFiles(
        of comparison: Comparison, in folder: Folder, connection: RunConnection, policy: RescanPolicy,
        isHashing: Bool, run: RunToken, rescan: inout ScheduledRescan, result: inout FolderRescan
    ) async throws {
        var unsaved = UnsavedFiles()
        do {
            var files = comparison.listedFiles.makeIterator()
            try await readFiles(
                atMost: { reader.maxReadsOfACheck }, connection: connection, run: run
            ) { unusedCount -> FileToRead<FileDecision>? in
                guard rescan.isLimitDecided(before: unusedCount), let file = files.next() else { return nil }
                let decision = comparison.decision(about: file)
                let fingerprintRead = decision.fingerprintRead(
                    isHashing: isHashing, twinIDsToRead: rescan.twins?.toRead ?? [], hasFailed: rescan.hasFailed(file)
                )
                return FileToRead(
                    listed: file,
                    folder: folder,
                    readsMedia: decision.readsMedia(isScheduled: policy == .scheduled),
                    readsFingerprint: rescan.allows(fingerprintRead),
                    ffprobe: rescan.ffprobe,
                    context: decision
                )
            } use: { read, firstReading in
                let (file, decision) = (read.listed, read.context)
                var reading = firstReading
                if reading.lacksFFprobe {
                    rescan.lacksFFprobe = true
                    result.isSettled = false
                }
                if read.readsFingerprint, reading.fingerprint == nil {
                    rescan.recordHashFailure(of: file)
                    result.isSettled = false
                }
                if let replaced = decision.itemReplacedUnnoticed(by: reading) {
                    // The details have to be of the same file, so the fingerprint is read once more
                    // after them.
                    rescan.countRead()
                    await forgetPictures(of: replaced, in: &rescan.changes)
                    reading = try await self.read(
                        file, in: folder, connection: connection, readsMedia: true, readsFingerprint: true,
                        rescan: &rescan
                    )
                }
                if let outcome = decision.outcome(of: reading) {
                    if outcome.owner?.isMissing == true {
                        // It may be a twin in the place of a missing photo, whose twins were looked for
                        // before this one was back. So matching reads them once more.
                        rescan.twins?.followedIDs = []
                    }
                    if outcome.isReplacement { rememberedLookups.notePhotoLeft() }
                    if outcome.isSaved {
                        unsaved.drafts.append(try MediaItemDraft(
                            file, as: reading, owner: outcome.owner, in: folder, dateAdded: clock.nowMilliseconds()
                        ))
                    }
                    unsaved.note(outcome, of: file)
                    result.add(outcome, at: file.path.canonicalKey)
                    // One more try, because that may have been the NAS. Those that stay damaged are only
                    // read again when it is the folder's turn.
                    if outcome.isNewFile, reading.failedToReadMedia(of: file) { result.isSettled = false }
                } else {
                    result.isSettled = false
                }
                if let id = decision.doneTwinID(readsFingerprint: read.readsFingerprint) {
                    if isHashing { unsaved.readTwinIDs.append(id) }
                    // If it fails again one day, that is another problem.
                    if reading.fingerprint != nil { failedTwinIDs.remove(id) }
                }
                if unsaved.drafts.count >= batchSize {
                    try save(&unsaved, in: folder, policy: policy, run: run, rescan: &rescan)
                }
            }
            try save(&unsaved, in: folder, policy: policy, run: run, rescan: &rescan)
        } catch {
            // What was already read is kept, while the run still owns the catalog. If saving is what failed,
            // it is tried once more, and only once. Should this fail, it is left to the next check, which
            // reads the files again because nothing was noted about them. The first error counts, because
            // it says why the check ended: an outage, or being canceled, must not become another one.
            try? save(&unsaved, in: folder, policy: policy, run: run, rescan: &rescan)
            throw error
        }
    }

    /// Saves what was read, and then notes what that means for the check. If the catalog refuses it, nothing
    /// is noted, and `unsaved` stays as it is.
    private func save(
        _ unsaved: inout UnsavedFiles, in folder: Folder, policy: RescanPolicy, run: RunToken,
        rescan: inout ScheduledRescan
    ) throws {
        if !unsaved.drafts.isEmpty {
            try save(unsaved.drafts, using: currentWriter(for: run))
        }
        if policy == .folderOpen {
            openedFileSizes.formUnion(unsaved.newSizes)
        } else if rescan.folderIDs != nil {
            rescan.newFileSizes.formUnion(unsaved.newSizes)
        }
        for one in unsaved.found { rescan.record(one, in: folder.id) }
        for id in unsaved.readTwinIDs { rescan.recordRead(ofTwin: id) }
        unsaved = UnsavedFiles()
    }
}

private extension Folder {
    /// Whether the folder above it is one of these. The root folder has none.
    func isInside(_ folderIDs: Set<Int64>) -> Bool {
        parentID.map(folderIDs.contains) ?? false
    }
}
