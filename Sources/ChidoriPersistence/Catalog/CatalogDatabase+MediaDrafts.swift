import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item upserts and metadata columns for `CatalogDatabase`.
extension CatalogDatabase {
    static func metadataColumns(
        for metadata: TechnicalMetadata
    ) -> (
        captureDate: Int64?,
        width: Int?,
        height: Int?,
        orientation: Int?,
        durationMilliseconds: Int64?,
        codec: String?
    ) {
        switch metadata {
        case .photo(let photo):
            return (
                photo.captureDate,
                photo.width,
                photo.height,
                photo.orientation?.rawValue,
                nil,
                nil
            )
        case .video(let video):
            return (
                video.captureDate,
                video.width,
                video.height,
                nil,
                video.durationMilliseconds,
                video.codec
            )
        case .unsupported:
            return (nil, nil, nil, nil, nil, nil)
        }
    }

    /// Upserts a batch of media item drafts in one transaction.
    ///
    /// `KnownFile.owner` decides which item a draft's file belongs to, from what the
    /// catalog has now, because the user can change labels and keywords while files are read.
    /// Without an owner, the file gets a new item with a fresh ID. Updating an
    /// item preserves its ID, date added and (while `KnownFile.isSameFile` says
    /// that the file is the same) the cached quick fingerprint. It takes
    /// over the draft's spelling of the path, because it is still the same path
    /// (D4). Two spellings of one path in the same batch are rejected instead of
    /// silently merging two files, and so is a batch with a missing folder.
    public func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        guard !drafts.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                var checkedFolders: [Int64: Folder] = [:]
                for draft in drafts {
                    let folder: Folder
                    if let cached = checkedFolders[draft.folderID] {
                        folder = cached
                    } else {
                        guard let row = try Row.fetchOne(
                            db,
                            sql: """
                                SELECT \(Self.folderColumns)
                                FROM folders WHERE id = ? LIMIT 1
                                """,
                            arguments: [draft.folderID]
                        ) else {
                            throw CatalogError.folderNotFound(draft.folderID)
                        }
                        let decoded = try Self.decodeFolder(row)
                        try decoded.checkContentsCanBePresent()
                        checkedFolders[draft.folderID] = decoded
                        folder = decoded
                    }
                    guard folder.volumeID == draft.volumeID else {
                        throw CatalogError.invalidFolder
                    }
                    guard draft.path.isDirectChild(of: folder.path) else {
                        throw CatalogError.invalidMediaItem
                    }
                }

                let (skippedPaths, newItemIDs) = try prepareItems(db, for: drafts)

                // All folders are on the root's volume, so the path is enough.
                var batchPaths: [String: RelativePath] = [:]
                for draft in drafts {
                    if let earlier = batchPaths.updateValue(draft.path, forKey: draft.path.canonicalKey),
                       !earlier.hasSameDisplaySpelling(as: draft.path) {
                        throw CatalogError.pathCollision(
                            volumeID: draft.volumeID,
                            canonicalKey: draft.path.canonicalKey
                        )
                    }
                    if skippedPaths.contains(draft.path.canonicalKey) {
                        continue
                    }
                    let columns = Self.metadataColumns(for: draft.metadata)
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                folder_id, kind, display_name, canonical_name,
                                capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash,
                                other_name
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT (folder_id, canonical_name) WHERE is_missing = 0
                            DO UPDATE SET
                                quick_hash = CASE
                                    WHEN media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at
                                    THEN excluded.quick_hash
                                    WHEN excluded.quick_hash IS NOT NULL
                                    THEN excluded.quick_hash
                                    ELSE media_items.quick_hash
                                END,
                                -- What was given to another file says nothing about this one.
                                unread_change = iif(
                                    media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at,
                                    NULL, media_items.unread_change
                                ),
                                given_annotations = iif(
                                    media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at,
                                    NULL, media_items.given_annotations
                                ),
                                display_name = excluded.display_name,
                                other_name = excluded.other_name,
                                kind = excluded.kind,
                                capture_date = excluded.capture_date,
                                width = excluded.width,
                                height = excluded.height,
                                orientation = excluded.orientation,
                                duration_ms = excluded.duration_ms,
                                codec = excluded.codec,
                                file_size = excluded.file_size,
                                modified_at = excluded.modified_at,
                                is_provisional = excluded.is_provisional
                            """,
                        arguments: [
                            draft.folderID,
                            draft.kind.rawValue,
                            draft.displayName,
                            draft.path.canonicalName,
                            columns.captureDate,
                            columns.width,
                            columns.height,
                            columns.orientation,
                            columns.durationMilliseconds,
                            columns.codec,
                            draft.fileSize,
                            draft.modifiedAt,
                            draft.dateAdded,
                            draft.isProvisional,
                            Self.quickHash(of: draft.contentFingerprint),
                            draft.otherName,
                        ]
                    )
                }
                for id in newItemIDs {
                    try db.execute(sql: "UPDATE media_items SET is_provisional = 1 WHERE id = ?", arguments: [id])
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Clears the way for the upsert, which finds an item only by its name. Whoever
    /// isn't the owner of the file there leaves its place, missing items whose files
    /// are back become present, and an unchanged item takes over a time that differs
    /// by less than a second. The upsert compares times exactly, so it keeps their
    /// fingerprint.
    ///
    /// The unique name index covers only items that aren't missing, so an item must
    /// leave before another one can come back.
    ///
    /// If the user gave an item something since its file was last read, the file decides whose
    /// that is (`takeFile`).
    ///
    /// - Returns: `skippedPaths` are those of files that were read before the user's last change
    ///   and showed another photo. That says nothing about the change, so they are read again
    ///   later. `newItemIDs` are the items that have to
    ///   be compared with missing ones, whatever their drafts say.
    private func prepareItems(
        _ db: Database, for drafts: [MediaItemDraft]
    ) throws -> (skippedPaths: Set<String>, newItemIDs: [Int64]) {
        var skippedPaths: Set<String> = []
        var newItemIDs: [Int64] = []
        for (folderID, drafts) in Dictionary(grouping: drafts, by: \.folderID) {
            let known = try Self.knownFiles(db, inFolder: folderID, names: Set(drafts.map { $0.path.canonicalName }))
            for draft in drafts {
                var sameName = known[draft.path.canonicalName] ?? []
                func findOwner() -> KnownFile? {
                    KnownFile.owner(
                        ofFileWithSize: draft.fileSize,
                        modifiedAt: draft.modifiedAt,
                        fingerprint: draft.contentFingerprint,
                        among: sameName
                    )
                }
                var owner = findOwner()
                if let unread = owner, let change = unread.unreadChange, draft.contentFingerprint != nil {
                    let isOtherPhoto = unread.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt)
                        && unread.hasOtherFingerprint(than: draft.contentFingerprint)
                    if draft.unreadChange != change {
                        if isOtherPhoto {
                            skippedPaths.insert(draft.path.canonicalKey)
                            continue
                        }
                        // Another photo may be there by now, so nobody knows which one was compared.
                        let item = try Self.fetchMediaItem(db, id: unread.itemID)
                        if item.isProvisional, try Self.hasTwin(db, item) {
                            newItemIDs.append(item.id)
                        }
                    } else if isOtherPhoto {
                        let item = try Self.fetchMediaItem(db, id: unread.itemID)
                        if let id = try takeFile(db, item, draft) {
                            newItemIDs.append(id)
                        }
                        let name = draft.path.canonicalName
                        sameName = try Self.knownFiles(db, inFolder: folderID, names: [name])[name] ?? []
                        owner = findOwner()
                    } else {
                        try endUnread(db, itemID: unread.itemID, change: change)
                    }
                }
                if let present = sameName.first(where: { !$0.isMissing }), present != owner {
                    if present.isAnnotated {
                        try markMediaItemsMissing(db, ids: [present.itemID])
                    } else {
                        try db.execute(sql: "DELETE FROM media_items WHERE id = ?", arguments: [present.itemID])
                    }
                }
                guard let owner, owner.isMissing || owner.modifiedAt != draft.modifiedAt,
                      owner.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt) else {
                    continue
                }
                try db.execute(
                    sql: "UPDATE media_items SET \(Self.isPresentAgainSQL), modified_at = ? WHERE id = ?",
                    arguments: [draft.modifiedAt, owner.itemID]
                )
            }
        }
        return (skippedPaths, newItemIDs)
    }

    /// Reads what is known about the files with these names, missing ones included.
    private static func knownFiles(
        _ db: Database, inFolder folderID: Int64, names: Set<String>
    ) throws -> [String: [KnownFile]] {
        var known: [String: [KnownFile]] = [:]
        let names = names.sorted()
        for start in stride(from: 0, to: names.count, by: 400) {
            let chunk = names[start..<min(start + 400, names.count)]
            for row in try Row.fetchAll(
                db,
                sql: itemsByNameSQL(nameCount: chunk.count),
                arguments: [folderID] + StatementArguments(chunk)
            ) {
                known[row["canonical_name"], default: []].append(KnownFile(
                    itemID: row["id"],
                    isMissing: row["is_missing"],
                    fileSize: row["file_size"],
                    modifiedAt: row["modified_at"],
                    isAnnotated: row["is_annotated"],
                    fingerprint: try fingerprint(fileSize: row["file_size"], quickHash: row["quick_hash"]),
                    unreadChange: row["unread_change"]
                ))
            }
        }
        return known
    }

    /// Finds a folder's items by name. Missing ones aren't in the unique name
    /// index, so this uses the one for sorting by name.
    static func itemsByNameSQL(nameCount: Int) -> String {
        let placeholders = Array(repeating: "?", count: nameCount).joined(separator: ",")
        return """
            SELECT id, canonical_name, is_missing, file_size, modified_at, quick_hash, unread_change,
                color_label IS NOT NULL OR EXISTS (
                    SELECT 1 FROM media_item_keywords WHERE item_id = media_items.id
                ) AS is_annotated
            FROM media_items
            WHERE folder_id = ? AND canonical_name IN (\(placeholders))
            """
    }
}
