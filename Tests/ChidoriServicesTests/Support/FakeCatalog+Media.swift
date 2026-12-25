import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's

extension FakeCatalog {
    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        let before = (
            storedMediaItems, nextMediaItemID, itemKeywords, givenAnnotations, matches
        )
        var isSaved = false
        defer {
            if !isSaved {
                (storedMediaItems, nextMediaItemID, itemKeywords, givenAnnotations, matches) = before
            }
        }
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
            var samePath: [MediaItem] = []
            func findOwner() -> KnownFile? {
                samePath = storedMediaItems.values.filter {
                    $0.volumeID == draft.volumeID && $0.path.canonicalKey == draft.path.canonicalKey
                }
                return KnownFile.owner(
                    ofFileWithSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    fingerprint: draft.contentFingerprint,
                    among: samePath.map { KnownFile($0) }
                )
            }
            var owner = findOwner()
            var isNewPhoto = false
            if let unread = owner, unread.unreadChange != nil, draft.contentFingerprint != nil,
               let item = storedMediaItems[unread.itemID] {
                let isOtherPhoto = item.fileSize == draft.fileSize
                    && KnownFile.isSameTime(item.modifiedAt, draft.modifiedAt)
                    && unread.hasOtherFingerprint(than: draft.contentFingerprint)
                if draft.unreadChange != unread.unreadChange {
                    if isOtherPhoto { continue }
                    isNewPhoto = item.isProvisional && hasTwin(item, among: storedMediaItems)
                } else if isOtherPhoto {
                    isNewPhoto = try takeFile(item, draft) != nil
                    owner = findOwner()
                } else {
                    endUnread(item.id, draft.unreadChange)
                    owner = findOwner()
                }
            }
            if let present = samePath.first(where: { !$0.isMissing }), present.id != owner?.itemID {
                storedMediaItems[present.id] = present.isAnnotated ? try present.markedMissing() : nil
            }
            if let owner, let existing = storedMediaItems[owner.itemID] {
                let fingerprint: ContentFingerprint?
                if owner.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt) {
                    fingerprint = draft.contentFingerprint ?? existing.contentFingerprint
                } else {
                    fingerprint = draft.contentFingerprint
                }
                storedMediaItems[existing.id] = try MediaItem(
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
                    isProvisional: draft.isProvisional || isNewPhoto,
                    colorLabel: existing.colorLabel,
                    hasKeywords: existing.hasKeywords,
                    otherName: draft.otherName,
                    // What was given to another file says nothing about this one.
                    unreadChange: owner.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt)
                        ? existing.unreadChange : nil
                )
            } else {
                let item = try MediaItem(
                    id: nextMediaItemID,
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
                storedMediaItems[nextMediaItemID] = item
                nextMediaItemID += 1
            }
        }
        isSaved = true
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
        var updatedKeywords = itemKeywords
        guard let adopted = try applyAdoption(
            item,
            removingProvisionalID: nil,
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


    private func hasTwin(_ item: MediaItem, among items: [Int64: MediaItem]) -> Bool {
        item.contentFingerprint != nil && items.values.contains { twin in
            KnownFile(twin).isSameFile(size: item.fileSize, modifiedAt: item.modifiedAt)
                && twin.contentFingerprint != item.contentFingerprint
        }
    }

    private func applyAdoption(
        _ item: MediaItem,
        removingProvisionalID: Int64?,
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
            if provisional.unreadChange != nil, hasTwin(provisional, among: items) {
                return nil
            }
        }
        guard let adopted = existing.takingOver(item.withAnnotations(of: provisional)) else {
            return nil
        }
        if let provisional {
            items.removeValue(forKey: provisional.id)
            let handedOver = keywords.removeValue(forKey: provisional.id) ?? []
            if !handedOver.isEmpty { keywords[item.id, default: []].formUnion(handedOver) }
            matches.add(toItem: item.id, label: provisional.colorLabel, keywordIDs: Array(handedOver))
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
    func withFingerprint(_ fingerprint: ContentFingerprint) throws -> MediaItem {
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
            isProvisional: isProvisional,
            colorLabel: colorLabel,
            hasKeywords: hasKeywords,
            otherName: otherName,
            unreadChange: unreadChange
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
            hasKeywords: hasKeywords ?? self.hasKeywords,
            otherName: otherName,
            unreadChange: unreadChange
        )
    }
}
