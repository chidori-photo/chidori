import ChidoriDomain
import ChidoriServices

extension FakeCatalog {
    private func annotations(_ item: MediaItem) -> Annotations {
        Annotations(label: item.colorLabel, keywordIDs: itemKeywords[item.id] ?? [])
    }

    /// Call it before the items change.
    func noteGiven(_ items: [MediaItem], _ give: (MediaItem, inout GivenAnnotations) -> Void) {
        lastUnreadChange += 1
        let present = items.filter { !$0.isMissing }
        for item in present {
            let known = item.unreadChange == nil ? nil : givenAnnotations[item.id]
            var given = known ?? GivenAnnotations(hadAny: item.isAnnotated)
            give(item, &given)
            givenAnnotations[item.id] = given
            storedMediaItems[item.id] = item.withUnreadChange(lastUnreadChange)
        }
        matches.startUnread(present.filter { $0.unreadChange == nil }.map(\.id))
    }

    func updateGiven(_ itemID: Int64, madeAt: Int, _ change: (inout GivenAnnotations) -> Void) {
        guard matches.isUnread(itemID, since: madeAt), var given = givenAnnotations[itemID] else { return }
        change(&given)
        givenAnnotations[itemID] = given
    }

    @discardableResult
    func endUnread(_ itemID: Int64, _ change: Int64?) -> Bool {
        guard let change, let item = storedMediaItems[itemID], item.unreadChange == change else { return false }
        storedMediaItems[itemID] = item.withUnreadChange(nil)
        givenAnnotations[itemID] = nil
        matches.endUnread(itemID)
        return true
    }

    func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool {
        guard let existing = storedMediaItems[item.id], existing.isStillInPlace(item) else { return false }
        let isNew = existing.contentFingerprint == nil
        if isNew { storedMediaItems[item.id] = try existing.withFingerprint(fingerprint) }
        guard isNew || existing.contentFingerprint == fingerprint else { return false }
        return endUnread(item.id, item.unreadChange) || isNew
    }

    func confirmFingerprints(of items: [MediaItem]) throws {
        for item in items { endUnread(item.id, item.unreadChange) }
    }

    func replacePhoto(of item: MediaItem, with draft: MediaItemDraft) throws -> Int64? {
        guard let now = storedMediaItems[item.id], !now.isMissing, now.isStillInPlace(item),
              now.unreadChange == draft.unreadChange,
              KnownFile(now).hasOtherFingerprint(than: draft.contentFingerprint) else { return nil }
        if now.unreadChange != nil {
            guard now.isAnnotated else { return nil }
            if let id = try takeFile(now, draft) { return id }
        }
        guard let now = storedMediaItems[now.id] else { return nil }
        storedMediaItems[now.id] = now.isAnnotated ? try now.markedMissing() : nil
        defer { nextMediaItemID += 1 }
        storedMediaItems[nextMediaItemID] = try photo(draft, inPlaceOf: now, id: nextMediaItemID, dateAdded: draft.dateAdded)
        return nextMediaItemID
    }

    private func photo(
        _ draft: MediaItemDraft, inPlaceOf item: MediaItem, id: Int64, dateAdded: Int64,
        with given: Annotations = Annotations()
    ) throws -> MediaItem {
        try MediaItem(
            id: id, volumeID: item.volumeID, folderID: item.folderID, kind: draft.kind, path: item.path,
            metadata: draft.metadata, fileSize: draft.fileSize, modifiedAt: draft.modifiedAt,
            dateAdded: dateAdded, contentFingerprint: draft.contentFingerprint,
            isProvisional: draft.fileSize > 0, colorLabel: given.label, hasKeywords: !given.keywordIDs.isEmpty
        )
    }

    func takeFile(_ item: MediaItem, _ draft: MediaItemDraft) throws -> Int64? {
        let given = givenAnnotations[item.id] ?? GivenAnnotations(hadAny: false)
        let (first, inFile) = given.divide(annotations(item))
        let keepsFirstPhoto = inFile.isEmpty || given.hadAny
        givenAnnotations[item.id] = nil
        matches.foundOtherPhoto(inPlaceOf: item.id, keepsFirstPhoto: keepsFirstPhoto)
        guard keepsFirstPhoto else {
            storedMediaItems[item.id] = try photo(draft, inPlaceOf: item, id: item.id, dateAdded: item.dateAdded, with: inFile)
            return item.id
        }
        let kept = item.withUnreadChange(nil).withColorLabel(first.label)
        guard !inFile.isEmpty else {
            storedMediaItems[item.id] = kept
            return nil
        }
        storedMediaItems[item.id] = try kept.markedMissing()
        try setKeywords(first.keywordIDs, of: try kept.markedMissing())
        if first.isEmpty { storedMediaItems[item.id] = nil }
        let new = try photo(draft, inPlaceOf: item, id: nextMediaItemID, dateAdded: draft.dateAdded, with: inFile)
        nextMediaItemID += 1
        storedMediaItems[new.id] = new
        try setKeywords(inFile.keywordIDs, of: new)
        return new.id
    }
}
