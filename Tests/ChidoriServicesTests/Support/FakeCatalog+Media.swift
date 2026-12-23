import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's

extension FakeCatalog {
    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        var updatedItems = storedMediaItems
        var nextID = nextMediaItemID
        var batchPaths: [String: RelativePath] = [:]
        for draft in drafts {
            guard let folder = storedFolders[draft.folderID] else {
                throw CatalogError.folderNotFound(draft.folderID)
            }
            guard folder.volumeID == draft.volumeID else {
                throw CatalogError.invalidFolder
            }
            guard draft.path.isDirectChild(of: folder.path) else {
                throw CatalogError.invalidMediaItem
            }
            if let earlier = batchPaths.updateValue(draft.path, forKey: draft.path.canonicalKey),
               !earlier.hasSameDisplaySpelling(as: draft.path) {
                throw CatalogError.pathCollision(
                    volumeID: draft.volumeID,
                    canonicalKey: draft.path.canonicalKey
                )
            }
            let samePath = updatedItems.values.filter {
                $0.volumeID == draft.volumeID && $0.path.canonicalKey == draft.path.canonicalKey
            }
            let owner = KnownFile.owner(
                ofFileWithSize: draft.fileSize,
                modifiedAt: draft.modifiedAt,
                among: samePath.map { KnownFile($0) }
            )
            if let owner, let existing = updatedItems[owner.itemID] {
                let replacedFingerprint = existing.colorLabel == draft.colorLabel
                    ? draft.replacedFingerprint
                    : nil
                if existing.isMissing, let replaced = samePath.first(where: { !$0.isMissing }) {
                    updatedItems[replaced.id] = try replaced.markedMissing()
                }
                let fingerprint: ContentFingerprint?
                if existing.fileSize == draft.fileSize,
                   existing.isMissing || existing.modifiedAt == draft.modifiedAt {
                    fingerprint = draft.contentFingerprint ?? existing.contentFingerprint
                } else {
                    fingerprint = draft.contentFingerprint
                }
                updatedItems[existing.id] = try MediaItem(
                    id: existing.id,
                    volumeID: draft.volumeID,
                    folderID: draft.folderID,
                    kind: draft.kind,
                    path: draft.path,
                    metadata: draft.metadata,
                    fileSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    dateAdded: existing.dateAdded,
                    contentFingerprint: fingerprint,
                    isProvisional: draft.isProvisional,
                    colorLabel: existing.colorLabel,
                    otherName: draft.otherName,
                    replacedFingerprint: replacedFingerprint
                )
            } else {
                let item = try MediaItem(
                    id: nextID,
                    volumeID: draft.volumeID,
                    folderID: draft.folderID,
                    kind: draft.kind,
                    path: draft.path,
                    metadata: draft.metadata,
                    fileSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    dateAdded: draft.dateAdded,
                    contentFingerprint: draft.contentFingerprint,
                    isProvisional: draft.isProvisional,
                    colorLabel: draft.colorLabel,
                    otherName: draft.otherName,
                    replacedFingerprint: draft.replacedFingerprint
                )
                updatedItems[nextID] = item
                nextID += 1
            }
        }
        storedMediaItems = updatedItems
        nextMediaItemID = nextID
    }

    func markMediaItemsMissing(ids: [Int64]) throws {
        var updatedItems = storedMediaItems
        for id in ids {
            guard let existing = updatedItems[id] else {
                throw CatalogError.mediaItemNotFound(id)
            }
            updatedItems[id] = try existing.markedMissing()
        }
        storedMediaItems = updatedItems
    }

    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        var updatedItems = storedMediaItems
        let adopted = try applyAdoption(
            item,
            removingProvisionalID: nil,
            items: &updatedItems
        )
        storedMediaItems = updatedItems
        return adopted
    }

    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        var updatedItems = storedMediaItems
        for id in markingMissingIDs {
            guard let existing = updatedItems[id] else {
                throw CatalogError.mediaItemNotFound(id)
            }
            updatedItems[id] = try existing.markedMissing()
        }
        var results: [MediaItem] = []
        for adoption in adoptions {
            results.append(try applyAdoption(
                adoption.item,
                removingProvisionalID: adoption.removeProvisionalID,
                items: &updatedItems
            ))
        }
        storedMediaItems = updatedItems
        return results
    }

    func swapReplacedMediaItems(oldItemID: Int64, provisionalItemID: Int64) throws {
        guard oldItemID != provisionalItemID,
              let old = storedMediaItems[oldItemID],
              let provisional = storedMediaItems[provisionalItemID],
              !old.isMissing, !old.isProvisional, old.colorLabel != nil,
              old.replacedFingerprint != nil,
              provisional.isProvisional, !provisional.isMissing,
              old.volumeID == provisional.volumeID else {
            throw CatalogError.invalidMediaItem
        }
        if let oldLabel = old.colorLabel, let newLabel = provisional.colorLabel,
           oldLabel != newLabel {
            throw CatalogError.invalidMediaItem
        }
        guard let oldFolder = storedFolders[old.folderID],
              let provisionalFolder = storedFolders[provisional.folderID] else {
            throw CatalogError.invalidFolder
        }
        _ = (oldFolder, provisionalFolder)
        let oldRow = try MediaItem(
            id: old.id,
            volumeID: old.volumeID,
            folderID: old.folderID,
            kind: old.kind,
            path: old.path,
            metadata: old.metadata,
            fileSize: old.fileSize,
            modifiedAt: old.modifiedAt,
            dateAdded: old.dateAdded,
            contentFingerprint: old.contentFingerprint,
            isMissing: false,
            isProvisional: false,
            colorLabel: old.colorLabel,
            otherName: old.otherName,
            replacedFingerprint: nil
        )
        let provisionalRow = try MediaItem(
            id: provisional.id,
            volumeID: provisional.volumeID,
            folderID: provisional.folderID,
            kind: provisional.kind,
            path: provisional.path,
            metadata: provisional.metadata,
            fileSize: provisional.fileSize,
            modifiedAt: provisional.modifiedAt,
            dateAdded: provisional.dateAdded,
            contentFingerprint: provisional.contentFingerprint,
            isMissing: false,
            isProvisional: true,
            colorLabel: provisional.colorLabel,
            otherName: provisional.otherName,
            replacedFingerprint: nil
        )
        let swappedOld = try MediaItem(
            id: old.id,
            volumeID: old.volumeID,
            folderID: provisionalRow.folderID,
            kind: provisionalRow.kind,
            path: provisionalRow.path,
            metadata: provisionalRow.metadata,
            fileSize: provisionalRow.fileSize,
            modifiedAt: provisionalRow.modifiedAt,
            dateAdded: old.dateAdded,
            contentFingerprint: provisionalRow.contentFingerprint,
            isMissing: false,
            isProvisional: false,
            colorLabel: old.colorLabel,
            otherName: provisionalRow.otherName,
            replacedFingerprint: nil
        )
        let swappedProvisional = try MediaItem(
            id: provisional.id,
            volumeID: provisional.volumeID,
            folderID: oldRow.folderID,
            kind: oldRow.kind,
            path: oldRow.path,
            metadata: oldRow.metadata,
            fileSize: oldRow.fileSize,
            modifiedAt: oldRow.modifiedAt,
            dateAdded: provisional.dateAdded,
            contentFingerprint: oldRow.contentFingerprint,
            isMissing: false,
            isProvisional: true,
            colorLabel: provisional.colorLabel,
            otherName: oldRow.otherName,
            replacedFingerprint: nil
        )
        var updated = storedMediaItems
        updated[old.id] = swappedOld
        updated[provisional.id] = swappedProvisional
        storedMediaItems = updated
    }

    private func applyAdoption(
        _ item: MediaItem,
        removingProvisionalID: Int64?,
        items: inout [Int64: MediaItem]
    ) throws -> MediaItem {
        guard !item.isMissing, !item.isProvisional else {
            throw CatalogError.invalidMediaItem
        }
        guard let existing = items[item.id] else {
            throw CatalogError.mediaItemNotFound(item.id)
        }
        guard existing.isMissing else {
            throw CatalogError.mediaItemNotMissing(item.id)
        }
        guard item.volumeID == existing.volumeID,
              item.dateAdded == existing.dateAdded else {
            throw CatalogError.invalidMediaItem
        }
        guard let folder = storedFolders[item.folderID] else {
            throw CatalogError.folderNotFound(item.folderID)
        }
        guard folder.volumeID == item.volumeID,
              item.path.isDirectChild(of: folder.path) else {
            throw CatalogError.invalidMediaItem
        }
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            guard let provisional = items[removingProvisionalID] else {
                throw CatalogError.mediaItemNotFound(removingProvisionalID)
            }
            guard provisional.isProvisional,
                  provisional.volumeID == item.volumeID,
                  provisional.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
        }
        let excludedProvisionalID = removingProvisionalID ?? -1
        if items.values.contains(where: {
            !$0.isMissing
                && $0.id != item.id
                && $0.id != excludedProvisionalID
                && $0.volumeID == item.volumeID
                && $0.path.canonicalKey == item.path.canonicalKey
        }) {
            throw CatalogError.pathCollision(
                volumeID: item.volumeID,
                canonicalKey: item.path.canonicalKey
            )
        }
        if let removingProvisionalID {
            items.removeValue(forKey: removingProvisionalID)
        }
        if let existingLabel = existing.colorLabel, let incomingLabel = item.colorLabel,
           existingLabel != incomingLabel {
            throw CatalogError.invalidMediaItem
        }
        let label = existing.colorLabel ?? item.colorLabel
        let replaced = item.replacedFingerprint ?? existing.replacedFingerprint
        let adopted = item
            .withColorLabel(label)
            .withReplacedFingerprintWithoutClearingLabel(replaced)
        items[item.id] = adopted
        return adopted
    }
}

extension FakeCatalog: MediaTestSeeding {
    func setContentFingerprint(
        folderID: Int64,
        canonicalKey: String,
        fingerprint: ContentFingerprint
    ) throws {
        guard let existing = storedMediaItems.values.first(where: {
            $0.folderID == folderID && $0.path.canonicalKey == canonicalKey
        }) else {
            throw CatalogError.storageFailure
        }
        storedMediaItems[existing.id] = try MediaItem(
            id: existing.id,
            volumeID: existing.volumeID,
            folderID: existing.folderID,
            kind: existing.kind,
            path: existing.path,
            metadata: existing.metadata,
            fileSize: existing.fileSize,
            modifiedAt: existing.modifiedAt,
            dateAdded: existing.dateAdded,
            contentFingerprint: fingerprint,
            isMissing: existing.isMissing,
            isProvisional: existing.isProvisional,
            colorLabel: existing.colorLabel,
            otherName: existing.otherName,
            replacedFingerprint: existing.replacedFingerprint
        )
    }
}

extension MediaItem {
    /// A missing copy without a second name, because no listing shows it. An
    /// earlier fingerprint becomes the item's own again.
    func markedMissing() throws -> MediaItem {
        let restoredFingerprint = replacedFingerprint ?? contentFingerprint
        return try MediaItem(
            id: id,
            volumeID: volumeID,
            folderID: folderID,
            kind: kind,
            path: path,
            metadata: metadata,
            fileSize: replacedFingerprint?.fileSize ?? fileSize,
            modifiedAt: modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: restoredFingerprint,
            isMissing: true,
            isProvisional: isProvisional,
            colorLabel: colorLabel
        )
    }

    func copy(path: RelativePath) throws -> MediaItem {
        try MediaItem(
            id: id,
            volumeID: volumeID,
            folderID: folderID,
            kind: kind,
            path: path,
            metadata: metadata,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: contentFingerprint,
            isMissing: isMissing,
            isProvisional: isProvisional,
            colorLabel: colorLabel,
            otherName: otherName,
            replacedFingerprint: replacedFingerprint
        )
    }
}
