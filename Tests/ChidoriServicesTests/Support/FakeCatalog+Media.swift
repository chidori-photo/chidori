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
            // A missing item can share its path with a present one, which wins.
            if let existing = samePath.first(where: { !$0.isMissing })
                ?? samePath.max(by: { $0.id < $1.id }) {
                let fingerprint: ContentFingerprint?
                if existing.fileSize == draft.fileSize && existing.modifiedAt == draft.modifiedAt {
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
                    randomKey: existing.randomKey,
                    metadata: draft.metadata,
                    fileSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    dateAdded: existing.dateAdded,
                    contentFingerprint: fingerprint,
                    isProvisional: draft.isProvisional,
                    colorLabel: existing.colorLabel,
                    otherName: draft.otherName
                )
            } else {
                let item = try MediaItem(
                    id: nextID,
                    volumeID: draft.volumeID,
                    folderID: draft.folderID,
                    kind: draft.kind,
                    path: draft.path,
                    randomKey: draft.randomKey,
                    metadata: draft.metadata,
                    fileSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    dateAdded: draft.dateAdded,
                    contentFingerprint: draft.contentFingerprint,
                    isProvisional: draft.isProvisional,
                    otherName: draft.otherName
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
            updatedItems[id] = try MediaItem(
                id: existing.id,
                volumeID: existing.volumeID,
                folderID: existing.folderID,
                kind: existing.kind,
                path: existing.path,
                randomKey: existing.randomKey,
                metadata: existing.metadata,
                fileSize: existing.fileSize,
                modifiedAt: existing.modifiedAt,
                dateAdded: existing.dateAdded,
                contentFingerprint: existing.contentFingerprint,
                isMissing: true,
                isProvisional: existing.isProvisional,
                colorLabel: existing.colorLabel
            )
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
            updatedItems[id] = try MediaItem(
                id: existing.id,
                volumeID: existing.volumeID,
                folderID: existing.folderID,
                kind: existing.kind,
                path: existing.path,
                randomKey: existing.randomKey,
                metadata: existing.metadata,
                fileSize: existing.fileSize,
                modifiedAt: existing.modifiedAt,
                dateAdded: existing.dateAdded,
                contentFingerprint: existing.contentFingerprint,
                isMissing: true,
                isProvisional: existing.isProvisional,
                colorLabel: existing.colorLabel
            )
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
              item.randomKey == existing.randomKey,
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
            $0.id != item.id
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
        let adopted = item.withColorLabel(existing.colorLabel)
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
            randomKey: existing.randomKey,
            metadata: existing.metadata,
            fileSize: existing.fileSize,
            modifiedAt: existing.modifiedAt,
            dateAdded: existing.dateAdded,
            contentFingerprint: fingerprint,
            isMissing: existing.isMissing,
            isProvisional: existing.isProvisional,
            colorLabel: existing.colorLabel,
            otherName: existing.otherName
        )
    }
}

extension MediaItem {
    func copy(path: RelativePath) throws -> MediaItem {
        try MediaItem(
            id: id,
            volumeID: volumeID,
            folderID: folderID,
            kind: kind,
            path: path,
            randomKey: randomKey,
            metadata: metadata,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: contentFingerprint,
            isMissing: isMissing,
            isProvisional: isProvisional,
            colorLabel: colorLabel,
            otherName: otherName
        )
    }
}
