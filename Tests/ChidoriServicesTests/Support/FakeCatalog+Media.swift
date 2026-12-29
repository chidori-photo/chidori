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
            try folder.checkContentsCanBePresent()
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
                fingerprint: draft.contentFingerprint,
                among: try samePath.map { KnownFile($0, isReadDue: try !itemIDsWithDueRead(among: [$0.id]).isEmpty) }
            )
            if let present = samePath.first(where: { !$0.isMissing }), present.id != owner?.itemID {
                updatedItems[present.id] = present.isAnnotated ? try present.markedMissing() : nil
            }
            if let owner, let existing = updatedItems[owner.itemID] {
                if owner.isReadDue, owner.isOtherPhoto(than: draft.contentFingerprint) {
                    for other in updatedItems.values where other.id != owner.itemID && !other.isMissing
                        && other.contentFingerprint == draft.contentFingerprint
                        && KnownFile.isSameTime(other.modifiedAt, draft.modifiedAt) {
                        updatedItems[other.id] = try other.withFingerprint(
                            other.isAnnotated ? other.contentFingerprint : nil, isProvisional: true
                        )
                    }
                }
                let fingerprint: ContentFingerprint?
                if owner.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt) {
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
                    isProvisional: draft.isProvisional || existing.isProvisional && draft.fileSize > 0,
                    colorLabel: existing.colorLabel,
                    rating: existing.rating,
                    hasKeywords: existing.hasKeywords,
                    otherName: draft.otherName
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

    func markCompared(_ compared: [MediaItem]) throws {
        for item in compared {
            guard let now = storedMediaItems[item.id], !now.isMissing, now.folderID == item.folderID,
                  now.path.canonicalName == item.path.canonicalName, now.fileSize == item.fileSize,
                  now.modifiedAt == item.modifiedAt, let fingerprint = now.contentFingerprint,
                  fingerprint == item.contentFingerprint else { continue }
            storedMediaItems[item.id] = try now.withFingerprint(fingerprint, isProvisional: false)
        }
    }

    func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool {
        guard let existing = storedMediaItems[item.id], existing.isStillInPlace(item),
              existing.contentFingerprint == nil else {
            return false
        }
        storedMediaItems[item.id] = try existing.withFingerprint(fingerprint)
        return true
    }

    func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64> {
        Set(itemIDs.filter { id in
            guard let item = storedMediaItems[id], !item.isMissing else { return false }
            return dueReads.isDue(id, having: item.colorLabel, rating: item.rating, keywordIDs: itemKeywords[id] ?? [])
        })
    }

    func endDueReads(of itemIDs: Set<Int64>) { dueReads.end(itemIDs) }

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
        var updatedKeywords = itemKeywords
        guard let adopted = try applyAdoption(
            item,
            removingProvisionalID: nil,
            mayMoveAnnotations: true,
            items: &updatedItems,
            keywords: &updatedKeywords
        ) else {
            throw CatalogError.invalidMediaItem
        }
        storedMediaItems = updatedItems
        itemKeywords = updatedKeywords
        return adopted
    }

    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        var updatedItems = storedMediaItems
        var updatedKeywords = itemKeywords
        let matchesBefore = matches
        // What fails leaves nothing behind, also not in `matches`.
        var isSaved = false
        defer { if !isSaved { matches = matchesBefore } }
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
                mayMoveAnnotations: adoption.mayMoveAnnotations,
                items: &updatedItems,
                keywords: &updatedKeywords
            ) {
                results.append(adopted)
            }
        }
        storedMediaItems = updatedItems
        itemKeywords = updatedKeywords
        isSaved = true
        return results
    }


    private func applyAdoption(
        _ item: MediaItem,
        removingProvisionalID: Int64?,
        mayMoveAnnotations: Bool,
        items: inout [Int64: MediaItem],
        keywords: inout [Int64: Set<Int64>]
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
        try folder.checkContentsCanBePresent()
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
                  provisional.contentFingerprint == item.contentFingerprint else {
                return nil
            }
        }
        guard mayMoveAnnotations || !existing.isAnnotated && provisional?.isAnnotated != true else {
            return nil
        }
        guard let adopted = existing.takingOver(item.withAnnotations(of: provisional)) else {
            return nil
        }
        if let provisional {
            items.removeValue(forKey: provisional.id)
            let handedOver = keywords.removeValue(forKey: provisional.id) ?? []
            if !handedOver.isEmpty { keywords[item.id, default: []].formUnion(handedOver) }
            matches.add(
                toItem: item.id, label: provisional.colorLabel, rating: provisional.rating,
                keywordIDs: Array(handedOver))
        }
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
        storedMediaItems[existing.id] = try existing.withFingerprint(fingerprint)
    }
}

extension MediaItem {
    func withFingerprint(_ fingerprint: ContentFingerprint?, isProvisional: Bool? = nil) throws -> MediaItem {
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
            contentFingerprint: fingerprint,
            isMissing: isMissing,
            isProvisional: isProvisional ?? self.isProvisional,
            colorLabel: colorLabel,
            rating: rating,
            hasKeywords: hasKeywords,
            otherName: otherName
        )
    }

    /// A missing copy without a second name, because no listing shows it.
    func markedMissing() throws -> MediaItem {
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
            isMissing: true,
            isProvisional: isProvisional,
            colorLabel: colorLabel,
            rating: rating,
            hasKeywords: hasKeywords
        )
    }

    func copy(path: RelativePath, hasKeywords: Bool? = nil) throws -> MediaItem {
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
            rating: rating,
            hasKeywords: hasKeywords ?? self.hasKeywords,
            otherName: otherName
        )
    }
}
