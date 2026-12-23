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
                    replacedPhoto: existing.replacedPhoto(after: draft)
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
            updatedItems[id] = try existing.markedMissing()
        }
        storedMediaItems = updatedItems
    }

    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        var updatedItems = storedMediaItems
        guard let adopted = try applyAdoption(
            item,
            removingProvisionalID: nil,
            items: &updatedItems
        ) else {
            throw CatalogError.invalidMediaItem
        }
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
            if let adopted = try applyAdoption(
                adoption.item,
                removingProvisionalID: adoption.removeProvisionalID,
                items: &updatedItems
            ) {
                results.append(adopted)
            }
        }
        storedMediaItems = updatedItems
        return results
    }

    func swapReplacedMediaItems(oldItemID: Int64, provisionalItemID: Int64) throws -> Bool {
        guard let old = storedMediaItems[oldItemID] else {
            throw CatalogError.mediaItemNotFound(oldItemID)
        }
        guard let provisional = storedMediaItems[provisionalItemID] else {
            throw CatalogError.mediaItemNotFound(provisionalItemID)
        }
        guard !old.isMissing,
              provisional.isProvisional, !provisional.isMissing,
              old.volumeID == provisional.volumeID else {
            throw CatalogError.invalidMediaItem
        }
        guard old.canSwapPlaces(with: provisional) else {
            return false
        }
        storedMediaItems[old.id] = try old.withFile(
            of: provisional, label: old.colorLabel, replacedPhoto: nil, isProvisional: false)
        storedMediaItems[provisional.id] = try provisional.withFile(
            of: old, label: provisional.labelAfterSwap, replacedPhoto: provisional.replacedPhoto,
            isProvisional: true)
        return true
    }

    private func applyAdoption(
        _ item: MediaItem,
        removingProvisionalID: Int64?,
        items: inout [Int64: MediaItem]
    ) throws -> MediaItem? {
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
        var provisional: MediaItem?
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            guard let found = items[removingProvisionalID] else {
                throw CatalogError.mediaItemNotFound(removingProvisionalID)
            }
            guard found.isProvisional,
                  found.volumeID == item.volumeID,
                  found.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
            provisional = found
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
        if let provisional {
            guard provisional.fileSize == item.fileSize,
                  provisional.modifiedAt == item.modifiedAt,
                  provisional.contentFingerprint == item.contentFingerprint,
                  existing.canTakeOverLabel(of: provisional) else {
                return nil
            }
            items.removeValue(forKey: provisional.id)
        }
        let adopted = try existing.withFile(
            of: item,
            label: existing.colorLabel ?? provisional?.colorLabel,
            replacedPhoto: existing.colorLabel == nil ? provisional?.replacedPhoto : nil,
            isProvisional: false
        )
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
            replacedPhoto: existing.replacedPhoto
        )
    }
}

extension MediaItem {
    /// A missing copy without a second name, because no listing shows it. It
    /// stands for the photo it remembers again.
    func markedMissing() throws -> MediaItem {
        let restored: TechnicalMetadata
        switch metadata {
        case .photo(let photo):
            restored = .photo(try PhotoMetadata(
                captureDate: replacedPhoto?.captureDate ?? photo.captureDate,
                width: photo.width, height: photo.height, orientation: photo.orientation))
        case .video(let video):
            restored = .video(try VideoMetadata(
                captureDate: replacedPhoto?.captureDate ?? video.captureDate,
                width: video.width, height: video.height,
                durationMilliseconds: video.durationMilliseconds, codec: video.codec))
        case .unsupported:
            restored = .unsupported
        }
        return try MediaItem(
            id: id,
            volumeID: volumeID,
            folderID: folderID,
            kind: kind,
            path: path,
            metadata: restored,
            fileSize: replacedPhoto?.fingerprint.fileSize ?? fileSize,
            modifiedAt: replacedPhoto?.modifiedAt ?? modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: replacedPhoto?.fingerprint ?? contentFingerprint,
            isMissing: true,
            isProvisional: isProvisional,
            colorLabel: colorLabel
        )
    }

    /// This item, present with the path and file of another one.
    func withFile(
        of item: MediaItem,
        label: Label?,
        replacedPhoto: ReplacedPhoto?,
        isProvisional: Bool
    ) throws -> MediaItem {
        try MediaItem(
            id: id,
            volumeID: item.volumeID,
            folderID: item.folderID,
            kind: item.kind,
            path: item.path,
            metadata: item.metadata,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: item.contentFingerprint,
            isProvisional: isProvisional,
            colorLabel: label,
            otherName: item.otherName,
            replacedPhoto: replacedPhoto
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
            replacedPhoto: replacedPhoto
        )
    }
}
