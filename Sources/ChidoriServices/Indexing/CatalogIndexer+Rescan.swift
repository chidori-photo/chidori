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

    private struct RescanDiskItem {
        let entry: FileEntry
        let path: RelativePath
        let fileSize: Int64
        let modifiedAt: Int64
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
        let sortedEntries = listed.sorted { $0.name < $1.name }

        // Register newly discovered direct child folders as notIndexed so they
        // stay honestly unindexed until a later explicit scope includes them.
        var existingChildrenByKey: [String: Folder] = [:]
        for child in try store.childFolders(parentID: folder.id) {
            guard existingChildrenByKey[child.path.canonicalKey] == nil else {
                throw CatalogError.invalidStoredData
            }
            existingChildrenByKey[child.path.canonicalKey] = child
        }
        var seenDirectoryKeys: Set<String> = []
        var addedSubfolders = 0
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .directory,
                  !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let childPath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            guard seenDirectoryKeys.insert(childPath.canonicalKey).inserted else {
                throw CatalogError.pathCollision(
                    volumeID: volume.id,
                    canonicalKey: childPath.canonicalKey
                )
            }
            if let existing = existingChildrenByKey[childPath.canonicalKey] {
                guard existing.path.hasSameDisplaySpelling(as: childPath) else {
                    throw CatalogError.pathCollision(
                        volumeID: volume.id,
                        canonicalKey: childPath.canonicalKey
                    )
                }
            } else {
                _ = try currentWriter(for: run).upsertFolder(
                    volumeID: volume.id,
                    parentID: folder.id,
                    path: childPath,
                    indexState: .notIndexed
                )
                addedSubfolders += 1
            }
        }

        var diskItems: [RescanDiskItem] = []
        var diskKeys: Set<String> = []
        for entry in sortedEntries {
            try Task.checkCancellation()
            guard entry.kind == .regularFile,
                  !EntryClassifier.isJunk(name: entry.name) else {
                continue
            }
            guard let relativePath = Self.childPath(of: folder.path, component: entry.name) else {
                continue
            }
            guard diskKeys.insert(relativePath.canonicalKey).inserted else {
                throw CatalogError.pathCollision(
                    volumeID: volume.id,
                    canonicalKey: relativePath.canonicalKey
                )
            }
            diskItems.append(RescanDiskItem(
                entry: entry,
                path: relativePath,
                fileSize: max(0, entry.fileSize ?? 0),
                modifiedAt: entry.modifiedAt ?? 0
            ))
        }

        let existingItems = try store.mediaItems(inFolder: folder.id)
        let existingByKey = try Self.itemsByPath(existingItems)
        var existingByID: [Int64: MediaItem] = [:]
        for item in existingItems {
            guard existingByID.updateValue(item, forKey: item.id) == nil else {
                throw CatalogError.invalidStoredData
            }
        }
        for disk in diskItems {
            if let existing = existingByKey[disk.path.canonicalKey] {
                guard existing.path.hasSameDisplaySpelling(as: disk.path) else {
                    throw CatalogError.pathCollision(
                        volumeID: volume.id,
                        canonicalKey: disk.path.canonicalKey
                    )
                }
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
                    contentFingerprint: matched.contentFingerprint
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
                        entryName: disk.entry.name,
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
                        isProvisional: existing.isProvisional && diskFingerprints[key] == nil
                    ))
                    updated += 1
                } else if policy == .scheduled,
                          let fingerprint = diskFingerprints[key],
                          existing.contentFingerprint == nil || existing.isProvisional {
                    // Backfill fingerprint without changing identity or counts;
                    // a provisional item is now a regular hashed item.
                    drafts.append(try MediaItemDraft(
                        volumeID: volume.id,
                        folderID: folder.id,
                        kind: existing.kind,
                        path: existing.path,
                        randomKey: existing.randomKey,
                        metadata: existing.metadata,
                        fileSize: existing.fileSize,
                        modifiedAt: existing.modifiedAt,
                        dateAdded: existing.dateAdded,
                        contentFingerprint: fingerprint,
                        isProvisional: false
                    ))
                }
            } else {
                let resolved = try await resolveMedia(
                    entryName: disk.entry.name,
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
                    isProvisional: policy == .folderOpen || diskFingerprints[key] == nil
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
            addedSubfolderCount: addedSubfolders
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
