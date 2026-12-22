import ChidoriDomain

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
        if currentRun?.kind == .indexJob,
           try store.activeIndexJob()?.status == .running {
            throw CatalogError.indexJobAlreadyActive
        }
        let run = beginRun(.rescan)
        defer { endRun(run) }
        do {
            guard let root = try store.rootFolder() else {
                throw CatalogError.rootFolderNotFound
            }
            guard root.volumeID == folder.volumeID,
                  let volume = try store.volume(id: folder.volumeID) else {
                throw CatalogError.invalidStoredData
            }
            let connection = try await connect(to: volume, rootID: root.id)
            let report = try await rescanFolderContents(
                folder: folder,
                connection: connection,
                policy: policy,
                run: run
            )
            try checkCanContinue(run)
            return report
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
    }

    /// Looks for the missing folders on the NAS again. Not done yet (#108).
    public func rescanMissingFolders(policy: RescanPolicy = .scheduled) async throws {}

    private struct RescanDiskItem {
        let listed: ListedEntry
        let fileSize: Int64
        let modifiedAt: Int64

        var path: RelativePath { listed.path }
    }

    private func rescanFolderContents(
        folder: Folder,
        connection: RunConnection,
        policy: RescanPolicy,
        run: RunToken
    ) async throws -> RescanReport {
        let volume = connection.volume
        let mountPath = connection.mount.path
        let listed: [FileEntry]
        do {
            listed = try await listEntries(of: folder, mountPath: mountPath)
        } catch let error as IndexingError {
            if case .fileSystemFailure = error {
                try await requireConnection(connection, after: folder)
            }
            throw error
        }
        try Task.checkCancellation()
        let existingItems = try store.mediaItems(inFolder: folder.id)
        let existingByKey = try Self.itemsByPath(existingItems)
        let existingChildrenByKey = try subfoldersByPath(of: folder)
        let listedFolders = Self.listedEntries(listed, of: .directory, in: folder) {
            existingChildrenByKey[$0]?.path
        }
        let listedFiles = Self.listedEntries(listed, of: .regularFile, in: folder) {
            existingByKey[$0]?.path
        }

        // Register newly discovered direct child folders as notIndexed so they
        // stay honestly unindexed until a later explicit scope includes them.
        // Known ones keep their state and take over a new spelling.
        var addedSubfolders = 0
        var updatedSubfolders = 0
        for entry in listedFolders {
            try Task.checkCancellation()
            let existing = existingChildrenByKey[entry.path.canonicalKey]
            if let existing, existing.isListed(as: entry.path, otherName: entry.otherName) {
                continue
            }
            _ = try currentWriter(for: run).upsertFolder(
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
        }
        updatedSubfolders += try forgetSecondNames(
            ofSubfolders: existingChildrenByKey,
            items: existingByKey,
            notIn: listedFolders + listedFiles,
            run: run
        )

        let diskItems = listedFiles.map { file in
            RescanDiskItem(
                listed: file,
                fileSize: max(0, file.entry.fileSize ?? 0),
                modifiedAt: file.entry.modifiedAt ?? 0
            )
        }
        let diskKeys = Set(diskItems.map(\.path.canonicalKey))

        var existingByID: [Int64: MediaItem] = [:]
        for item in existingItems {
            guard existingByID.updateValue(item, forKey: item.id) == nil else {
                throw CatalogError.invalidStoredData
            }
        }

        var missingCandidates: [MissingMediaCandidate] = []
        var newlyMissingIDs: [Int64] = []
        for item in existingItems where !diskKeys.contains(item.path.canonicalKey) {
            missingCandidates.append(try MissingMediaCandidate(
                itemID: item.id,
                fileSize: item.fileSize,
                fingerprint: item.contentFingerprint
            ))
            if !item.isMissing {
                newlyMissingIDs.append(item.id)
            }
        }

        // Folder-open rescans never hash. Scheduled rescans hash every new path
        // (so future renames can match and new items are backfilled) and any
        // existing item still lacking a fingerprint.
        var diskFingerprints: [String: ContentFingerprint] = [:]
        if policy == .scheduled {
            for disk in diskItems {
                try checkCanContinue(run)
                let key = disk.path.canonicalKey
                let existing = existingByKey[key]
                let needsHash = existing == nil
                    || existing?.contentFingerprint == nil
                    || existing?.isProvisional == true
                guard needsHash else {
                    continue
                }
                let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
                if let fingerprint = try await rescanFingerprint(
                    atPath: absolutePath,
                    expectedSize: disk.fileSize,
                    folder: folder,
                    connection: connection
                ) {
                    diskFingerprints[key] = fingerprint
                }
            }
        }

        var matches: [RenameMoveMatch] = []
        if policy == .scheduled, !missingCandidates.isEmpty {
            var newPathCandidates: [NewPathCandidate] = []
            for disk in diskItems {
                let existing = existingByKey[disk.path.canonicalKey]
                guard existing == nil || existing?.isProvisional == true else {
                    continue
                }
                newPathCandidates.append(try NewPathCandidate(
                    path: disk.path,
                    fileSize: disk.fileSize,
                    fingerprint: diskFingerprints[disk.path.canonicalKey]
                ))
            }
            matches = try RenameMoveMatcher.match(
                missingItems: missingCandidates,
                newPaths: newPathCandidates
            )
        }
        var matchedItemByNewKey: [String: MediaItem] = [:]
        var matchedProvisionalIDByNewKey: [String: Int64] = [:]
        var matchedItemIDs: Set<Int64> = []
        for match in matches {
            guard let item = existingByID[match.itemID] else {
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
        for disk in diskItems {
            try checkCanContinue(run)
            let key = disk.path.canonicalKey
            let absolutePath = Self.absolutePath(mountPath: mountPath, relative: disk.path)
            if let matched = matchedItemByNewKey[key] {
                let resolved = try await resolveMedia(
                    entryName: disk.listed.entry.name,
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
                    otherName: disk.listed.otherName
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
                    resolved = try await resolveMedia(
                        entryName: disk.listed.entry.name,
                        absolutePath: absolutePath,
                        folder: folder,
                        connection: connection
                    )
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
                        otherName: disk.listed.otherName
                    ))
                    updated += 1
                } else {
                    let isRenamed = !existing.isListed(as: disk.path, otherName: disk.listed.otherName)
                    // Hashed above only if the item still needed it. An item
                    // with a fingerprint is no longer provisional.
                    let fingerprint = diskFingerprints[key]
                    if isRenamed || fingerprint != nil {
                        drafts.append(try MediaItemDraft(
                            unchanged: existing,
                            path: disk.path,
                            otherName: disk.listed.otherName,
                            contentFingerprint: fingerprint
                        ))
                    }
                    if isRenamed {
                        updated += 1
                    }
                }
            } else {
                let resolved = try await resolveMedia(
                    entryName: disk.listed.entry.name,
                    absolutePath: absolutePath,
                    folder: folder,
                    connection: connection
                )
                drafts.append(try MediaItemDraft(
                    volumeID: volume.id,
                    folderID: folder.id,
                    kind: resolved.kind,
                    path: disk.path,
                    randomKey: randomGenerator.nextRandomKey(),
                    metadata: resolved.metadata,
                    fileSize: disk.fileSize,
                    modifiedAt: disk.modifiedAt,
                    dateAdded: clock.nowMilliseconds(),
                    contentFingerprint: diskFingerprints[key],
                    isProvisional: policy == .folderOpen || diskFingerprints[key] == nil,
                    otherName: disk.listed.otherName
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
        if !newlyMissingIDs.isEmpty || !adoptions.isEmpty {
            _ = try currentWriter(for: run).applyRenameMoveAdoptions(
                markingMissingIDs: newlyMissingIDs,
                adoptions: adoptions
            )
        }
        let adoptedNewlyMissing = newlyMissingIDs.filter { matchedItemIDs.contains($0) }.count
        return RescanReport(
            folderID: folder.id,
            addedItemCount: added,
            updatedItemCount: updated,
            newlyMissingItemCount: newlyMissingIDs.count - adoptedNewlyMissing,
            adoptedRenameMoveCount: adopted,
            addedSubfolderCount: addedSubfolders,
            updatedSubfolderCount: updatedSubfolders,
            missingSubfolderCount: 0
        )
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
