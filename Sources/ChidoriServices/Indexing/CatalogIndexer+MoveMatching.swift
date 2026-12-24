import ChidoriDomain

/// Whole-library matching of provisional items with missing
/// items (decision 0017, section 4; issues #109 and #128).
extension CatalogIndexer {
    /// Runs one matching round over the whole library.
    ///
    /// Present items that still carry a matching fingerprint are looked up on
    /// the NAS first, so a copy stays a copy and a moved original becomes a
    /// missing candidate. Missing candidates are then paired with provisional
    /// items one-to-one.
    ///
    /// Without a match, fingerprinted provisional items become ordinary ones.
    /// Nothing is cleared when another provisional item of the same size has
    /// not been hashed yet in this pass.
    ///
    /// The user can change labels meanwhile, so only the catalog decides whether
    /// they allow a match, in the transaction that makes it.
    func matchAcrossLibrary(
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> MoveMatchSummary {
        var newItemCounts: [ContentFingerprint: Int] = [:]
        for item in try store.provisionalMediaItems() where !item.isMissing {
            if let fingerprint = item.contentFingerprint {
                newItemCounts[fingerprint, default: 0] += 1
            }
        }
        guard !newItemCounts.isEmpty else {
            return MoveMatchSummary()
        }
        var blockedSizes = try await lookUpPresentItems(
            like: newItemCounts,
            connection: connection,
            run: run,
            rescan: &rescan
        )

        // Work from the catalog again after lookups may have changed items.
        var groupsBySize: [Int64: [ContentFingerprint: [MediaItem]]] = [:]
        for item in try store.provisionalMediaItems() where !item.isMissing {
            if let fingerprint = item.contentFingerprint {
                groupsBySize[item.fileSize, default: [:]][fingerprint, default: []].append(item)
            } else if !rescan.failedPaths.contains(item.path.canonicalKey) {
                blockedSizes.insert(item.fileSize)
            }
        }

        var summary = MoveMatchSummary()
        var unmatched: [MediaItem] = []
        for size in groupsBySize.keys.sorted() where !blockedSizes.contains(size) {
            guard let groups = groupsBySize[size] else {
                continue
            }
            // Thousands of files can have the same size, so read them only once.
            let missing = Dictionary(
                grouping: try store.mediaItems(fileSize: size).filter {
                    $0.isMissing && !($0.isProvisional && !$0.isAnnotated)
                },
                by: \.contentFingerprint
            )
            for (fingerprint, group) in groups.sorted(by: { $0.key.sha256 < $1.key.sha256 }) {
                try await giveWay(run)
                let candidates = missing[fingerprint] ?? []
                if try !adopt(group, by: candidates, run: run, summary: &summary, rescan: &rescan) {
                    unmatched += group
                }
            }
        }

        // Provisional items that were hashed and compared but found no match
        // become ordinary.
        for start in stride(from: 0, to: unmatched.count, by: batchSize) {
            try await giveWay(run)
            try currentWriter(for: run).upsertMediaItems(
                unmatched[start..<min(start + batchSize, unmatched.count)].map {
                    try MediaItemDraft(
                        unchanged: $0,
                        path: $0.path,
                        otherName: $0.otherName,
                        contentFingerprint: $0.contentFingerprint
                    )
                }
            )
        }
        return summary
    }

    /// Lets waiting calls run, such as opening a folder, and ends this run if one
    /// of them took over. An actor runs nothing else until its current call
    /// suspends, so a long loop without an `await` would hold up everything.
    func giveWay(_ run: RunToken) async throws {
        await Task.yield()
        try checkCanContinue(run)
    }

    /// Lets the only missing candidate take over the only new item. Returns whether
    /// it did.
    private func adopt(
        _ group: [MediaItem],
        by candidates: [MediaItem],
        run: RunToken,
        summary: inout MoveMatchSummary,
        rescan: inout ScheduledRescan
    ) throws -> Bool {
        guard group.count == 1, candidates.count == 1,
              let provisional = group.first, let missing = candidates.first else {
            return false
        }
        let candidate = try MediaItem(
            id: missing.id,
            volumeID: missing.volumeID,
            folderID: provisional.folderID,
            kind: provisional.kind,
            path: provisional.path,
            metadata: provisional.metadata,
            fileSize: provisional.fileSize,
            modifiedAt: provisional.modifiedAt,
            dateAdded: missing.dateAdded,
            contentFingerprint: provisional.contentFingerprint,
            otherName: provisional.otherName
        )
        let adopted = try currentWriter(for: run).applyRenameMoveAdoptions(
            markingMissingIDs: [],
            adoptions: [RenameMoveAdoption(item: candidate, removeProvisionalID: provisional.id)]
        )
        guard !adopted.isEmpty else {
            return false
        }
        summary.destinationFolderByProvisionalKey[provisional.path.canonicalKey] = provisional.folderID
        summary.originalFolderByItemID[missing.id] = missing.folderID
        rescan.changes.itemFolderIDs.formUnion([provisional.folderID, missing.folderID])
        rescan.changes.replacedItemIDs[provisional.id] = missing.id
        // A missing folder is only shown while it has items.
        if try store.folder(id: missing.folderID)?.isMissing == true {
            rescan.changes.hasFolderChanges = true
        }
        return true
    }

    /// Looks up present items that carry one of the fingerprints. A moved photo
    /// whose source folder hasn't been scanned yet still counts as present, but
    /// is gone from the NAS. Returns the sizes for which this can't be decided.
    ///
    /// A photo with a label or keywords has a fingerprint right away, so it may have moved while it was
    /// provisional itself. If another provisional item has the same one, that may be
    /// its new place, and it is looked up as well.
    /// - Parameter newItemCounts: How many present provisional items have each fingerprint.
    private func lookUpPresentItems(
        like newItemCounts: [ContentFingerprint: Int],
        connection: RunConnection,
        run: RunToken,
        rescan: inout ScheduledRescan
    ) async throws -> Set<Int64> {
        var present: [MediaItem] = []
        for size in Set(newItemCounts.keys.map(\.fileSize)).sorted() {
            try await giveWay(run)
            present += try store.mediaItems(fileSize: size).filter { item in
                guard !item.isMissing, let count = item.contentFingerprint.flatMap({ newItemCounts[$0] }) else {
                    return false
                }
                return !item.isProvisional || item.isAnnotated && count > 1
            }
        }
        var undecidedSizes: Set<Int64> = []
        var goneItems: [MediaItem] = []
        for item in present {
            try checkCanContinue(run)
            switch try await probePresentItem(item, connection: connection, run: run) {
            case .unchanged: break
            case .changed: rescan.changes.itemFolderIDs.insert(item.folderID)
            case .gone: goneItems.append(item)
            case .unknown: undecidedSizes.insert(item.fileSize)
            }
        }
        // A missing file is only marked missing after its own lookup and a
        // connection check before and after (decision 0016).
        for (folderID, items) in Dictionary(grouping: goneItems, by: \.folderID).sorted(by: { $0.key < $1.key }) {
            var confirmedIDs: Set<Int64> = []
            if let folder = try store.folder(id: folderID) {
                confirmedIDs = Set(try await confirm(
                    Absence(items: items),
                    in: folder,
                    connection: connection,
                    run: run
                ).items.map(\.id))
                try currentWriter(for: run).markMediaItemsMissing(ids: confirmedIDs.sorted())
                if !confirmedIDs.isEmpty {
                    rescan.changes.itemFolderIDs.insert(folderID)
                }
            }
            for item in items where !confirmedIDs.contains(item.id) {
                undecidedSizes.insert(item.fileSize)
            }
        }
        return undecidedSizes
    }

    private enum PresentItemLookup {
        case unchanged
        case gone
        case changed
        case unknown
    }

    /// Looks up an item that still counts as present on the NAS.
    private func probePresentItem(
        _ item: MediaItem,
        connection: RunConnection,
        run: RunToken
    ) async throws -> PresentItemLookup {
        guard let folder = try store.folder(id: item.folderID) else {
            return .unknown
        }
        let absolutePath = Self.absolutePath(mountPath: connection.mount.path, relative: item.path)
        do {
            let fileSystem = self.fileSystem
            let entry = try await reader.read {
                try fileSystem.entry(atPath: absolutePath)
            }
            guard let entry else {
                return .gone
            }
            guard entry.kind == .regularFile else {
                return .gone
            }
            guard let file = ListedFile(entry, path: item.path, otherName: item.otherName) else {
                return .unknown
            }
            if file.isFile(of: item) {
                return .unchanged
            }
            // Another file is there. The catalog may let the item go missing for it.
            let comparison = try compare([entry], with: folder)
            guard let listed = comparison.listedFiles.first else {
                return .unknown
            }
            let reading = try await read(
                listed, in: folder, connection: connection, readsMedia: true, readsFingerprint: true
            )
            try currentWriter(for: run).upsertMediaItems([draft(
                for: listed,
                as: reading,
                owner: comparison.item(for: listed, fingerprint: reading.fingerprint),
                in: folder
            )])
            return .changed
        } catch FileSystemError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch where error is FileSystemError || error is NASReadError {
            // One slow or unreadable file doesn't mean that the NAS is gone. If
            // another file can be read, only this one stays undecided.
            try await requireConnection(connection, after: folder, absence: Absence(items: [item]))
            return .unknown
        } catch {
            if FolderFailure(indexingError: error) != nil {
                return .unknown
            }
            throw error
        }
    }
}
