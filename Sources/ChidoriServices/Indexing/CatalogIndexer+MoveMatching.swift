import ChidoriDomain

/// Whole-library matching of provisional items with missing and replaced
/// items (decision 0017, section 4; issues #109 and #128).
extension CatalogIndexer {
    /// Runs one matching round over the whole library.
    ///
    /// Present items that still carry a matching fingerprint are looked up on
    /// the NAS first, so a copy stays a copy and a moved original becomes a
    /// missing candidate. Missing candidates are then paired with provisional
    /// items one-to-one. A labeled item whose replacement remembered an
    /// earlier fingerprint swaps with a provisional item of the same name when
    /// no missing item has that fingerprint.
    ///
    /// Without a match, fingerprinted provisional items become ordinary ones.
    /// Nothing is cleared when another provisional item of the same size has
    /// not been hashed yet in this pass.
    func matchAcrossLibrary(
        connection: RunConnection,
        run: RunToken,
        pass: RescanPass
    ) async throws -> MoveMatchSummary {
        try checkCanContinue(run)
        var summary = MoveMatchSummary()
        let initialProvisional = try store.provisionalMediaItems()
            .filter { !$0.isMissing && $0.fileSize > 0 && $0.contentFingerprint != nil }
        guard !initialProvisional.isEmpty else {
            return summary
        }
        let fingerprints = Set(initialProvisional.compactMap(\.contentFingerprint))
        let sizes = Set(initialProvisional.map(\.fileSize))

        // Look up present items that still carry one of the fingerprints. A
        // moved photo whose source folder hasn't been scanned yet is still
        // present in the catalog, but gone from the NAS.
        var presentByID: [Int64: MediaItem] = [:]
        for size in sizes {
            for item in try store.mediaItems(fileSize: size)
            where !item.isMissing && !item.isProvisional {
                if let fingerprint = item.contentFingerprint,
                   fingerprints.contains(fingerprint) {
                    presentByID[item.id] = item
                }
            }
        }
        var undecidedSizes: Set<Int64> = []
        var goneItems: [MediaItem] = []
        for item in presentByID.values.sorted(by: { $0.id < $1.id }) {
            try checkCanContinue(run)
            switch try await probePresentItem(item, connection: connection, run: run) {
            case .unchanged:
                break
            case .gone:
                goneItems.append(item)
            case .changed:
                break
            case .unknown:
                undecidedSizes.insert(item.fileSize)
            }
        }
        if !goneItems.isEmpty {
            // A missing file is only marked missing after its own lookup and a
            // connection check before and after (decision 0016).
            let groups = Dictionary(grouping: goneItems, by: \.folderID)
            for folderID in groups.keys.sorted() {
                guard let items = groups[folderID], let folder = try store.folder(id: folderID) else {
                    for item in groups[folderID] ?? [] {
                        undecidedSizes.insert(item.fileSize)
                    }
                    continue
                }
                let confirmed = try await confirm(
                    Absence(items: items),
                    in: folder,
                    connection: connection,
                    run: run
                )
                let confirmedIDs = Set(confirmed.items.map(\.id))
                if !confirmedIDs.isEmpty {
                    try currentWriter(for: run).markMediaItemsMissing(
                        ids: confirmedIDs.sorted()
                    )
                }
                for item in items where !confirmedIDs.contains(item.id) {
                    undecidedSizes.insert(item.fileSize)
                }
            }
        }

        // Work from the catalog again after lookups may have changed items.
        let provisionalAfterProbe = try store.provisionalMediaItems()
        var blockedSizes: Set<Int64> = undecidedSizes
        for provisional in provisionalAfterProbe
        where !provisional.isMissing && provisional.fileSize > 0
            && provisional.contentFingerprint == nil
            && !pass.attemptedPaths.contains(provisional.path.canonicalKey) {
            blockedSizes.insert(provisional.fileSize)
        }
        let fingerprintedProvisional = provisionalAfterProbe.filter {
            !$0.isMissing && $0.fileSize > 0 && $0.contentFingerprint != nil
        }
        var itemsBySize: [Int64: [MediaItem]] = [:]
        for size in Set(fingerprintedProvisional.map(\.fileSize)) {
            itemsBySize[size] = try store.mediaItems(fileSize: size)
        }

        // Pair missing candidates with provisional items, one-to-one.
        var matchedProvisionalIDs: Set<Int64> = []
        let provisionalGroups = Dictionary(
            grouping: fingerprintedProvisional,
            by: { $0.contentFingerprint }
        )
        for fingerprint in provisionalGroups.keys.sorted(by: Self.fingerprintOrder) {
            try checkCanContinue(run)
            guard let fingerprint,
                  let group = provisionalGroups[fingerprint],
                  !blockedSizes.contains(fingerprint.fileSize) else {
                continue
            }
            let items = itemsBySize[fingerprint.fileSize] ?? []
            let missingCandidates = items.filter {
                $0.isMissing
                    && $0.contentFingerprint == fingerprint
                    && !($0.isProvisional && $0.colorLabel == nil)
            }
            guard group.count == 1,
                  missingCandidates.count == 1,
                  let provisional = group.first,
                  let missing = missingCandidates.first else {
                continue
            }
            if let oldLabel = missing.colorLabel, let newLabel = provisional.colorLabel,
               oldLabel != newLabel {
                continue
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
                colorLabel: provisional.colorLabel,
                otherName: provisional.otherName,
                replacedFingerprint: missing.replacedFingerprint
            )
            _ = try currentWriter(for: run).applyRenameMoveAdoptions(
                markingMissingIDs: [],
                adoptions: [RenameMoveAdoption(
                    item: candidate,
                    removeProvisionalID: provisional.id
                )]
            )
            summary.destinationFolderByProvisionalKey[provisional.path.canonicalKey] = provisional.folderID
            summary.originalFolderByItemID[missing.id] = missing.folderID
            matchedProvisionalIDs.insert(provisional.id)
        }

        // Match a labeled item that remembered an earlier fingerprint with a
        // provisional item of the same file name, when no missing item has it.
        let remainingProvisional = try store.provisionalMediaItems().filter {
            !$0.isMissing && $0.fileSize > 0 && $0.contentFingerprint != nil
                && !matchedProvisionalIDs.contains($0.id)
        }
        var swappedProvisionalIDs: Set<Int64> = []
        let remainingGroups = Dictionary(
            grouping: remainingProvisional,
            by: { $0.contentFingerprint }
        )
        for fingerprint in remainingGroups.keys.sorted(by: Self.fingerprintOrder) {
            try checkCanContinue(run)
            guard let fingerprint,
                  let group = remainingGroups[fingerprint],
                  !blockedSizes.contains(fingerprint.fileSize) else {
                continue
            }
            let missingWithFingerprint = try store.mediaItems(fileSize: fingerprint.fileSize)
                .contains {
                    $0.isMissing && $0.contentFingerprint == fingerprint
                        && !($0.isProvisional && $0.colorLabel == nil)
                }
            guard !missingWithFingerprint else {
                continue
            }
            let replaced = try store.mediaItems(withReplacedFingerprint: fingerprint)
                .filter {
                    !$0.isMissing && !$0.isProvisional && $0.colorLabel != nil
                        && $0.replacedFingerprint == fingerprint
                }
            guard replaced.count == 1, let oldItem = replaced.first else {
                continue
            }
            let sameName = group.filter {
                Self.fileNameKey($0.path) == Self.fileNameKey(oldItem.path)
            }
            guard sameName.count == 1, let provisional = sameName.first else {
                continue
            }
            if let oldLabel = oldItem.colorLabel, let newLabel = provisional.colorLabel,
               oldLabel != newLabel {
                continue
            }
            try currentWriter(for: run).swapReplacedMediaItems(
                oldItemID: oldItem.id,
                provisionalItemID: provisional.id
            )
            summary.destinationFolderByProvisionalKey[provisional.path.canonicalKey] = provisional.folderID
            summary.originalFolderByItemID[oldItem.id] = oldItem.folderID
            swappedProvisionalIDs.insert(provisional.id)
        }

        // Provisional items that were hashed and compared but found no match
        // become ordinary, unless a same-size provisional item is still
        // waiting to be hashed.
        let afterMatches = try store.provisionalMediaItems().filter {
            !$0.isMissing && $0.fileSize > 0 && $0.contentFingerprint != nil
                && !swappedProvisionalIDs.contains($0.id)
                && !matchedProvisionalIDs.contains($0.id)
                && !blockedSizes.contains($0.fileSize)
        }
        try checkCanContinue(run)
        if !afterMatches.isEmpty {
            let drafts = try afterMatches.map {
                try MediaItemDraft(
                    unchanged: $0,
                    path: $0.path,
                    otherName: $0.otherName,
                    contentFingerprint: $0.contentFingerprint,
                    replacedFingerprint: $0.replacedFingerprint
                )
            }
            try currentWriter(for: run).upsertMediaItems(drafts)
        }
        return summary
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
            let size = entry.fileSize ?? 0
            let modified = entry.modifiedAt ?? 0
            if size == item.fileSize && modified == item.modifiedAt {
                return .unchanged
            }
            let resolved = try await resolveMedia(
                entryName: item.displayName,
                absolutePath: absolutePath,
                folder: folder,
                connection: connection
            )
            let replaced = Self.replacedFingerprintForUpdate(
                existing: item,
                kind: resolved.kind,
                newCaptureDate: Self.captureDate(of: resolved.metadata),
                ownFingerprint: nil,
                unchangedFile: false
            )
            let draft = try MediaItemDraft(
                volumeID: item.volumeID,
                folderID: item.folderID,
                kind: resolved.kind,
                path: item.path,
                metadata: resolved.metadata,
                fileSize: size,
                modifiedAt: modified,
                dateAdded: item.dateAdded,
                contentFingerprint: nil,
                isProvisional: item.isProvisional,
                otherName: item.otherName,
                replacedFingerprint: replaced,
                colorLabel: item.colorLabel
            )
            try currentWriter(for: run).upsertMediaItems([draft])
            return .changed
        } catch FileSystemError.unavailable {
            throw IndexingError.volumeDisconnected(folderID: folder.id)
        } catch is FileSystemError {
            try await requireConnection(
                connection,
                after: folder,
                absence: Absence(items: [item])
            )
            return .unknown
        } catch NASReadError.timedOut {
            try await requireConnection(
                connection,
                after: folder,
                absence: Absence(items: [item])
            )
            return .unknown
        } catch {
            if FolderFailure(indexingError: error) != nil {
                return .unknown
            }
            throw error
        }
    }

    private static func fingerprintOrder(
        _ lhs: ContentFingerprint?,
        _ rhs: ContentFingerprint?
    ) -> Bool {
        let left = lhs?.sha256 ?? ""
        let right = rhs?.sha256 ?? ""
        if left != right {
            return left < right
        }
        return (lhs?.fileSize ?? -1) < (rhs?.fileSize ?? -1)
    }

    /// The canonical last path component, for matching same names ignoring
    /// case and Unicode form (decision 0017).
    private static func fileNameKey(_ path: RelativePath) -> String {
        let key = path.canonicalKey
        guard let slash = key.utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return key
        }
        return String(key[key.utf8.index(after: slash)...])
    }
}
