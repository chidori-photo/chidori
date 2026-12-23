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
    /// `KnownFile.owner` decides which item a draft's file belongs to; without
    /// one, it gets a new item with a fresh ID. A missing item that comes back
    /// takes the place of the present one, which becomes missing. Updating an
    /// item preserves its ID, date added and (while `KnownFile.isSameFile` says
    /// that the file is the same) the cached quick fingerprint. It takes
    /// over the draft's spelling of the path, because it is still the same path
    /// (D4). Two spellings of one path in the same batch are rejected instead of
    /// silently merging two files. Which replaced photo a labeled item remembers
    /// is decided here, from what the catalog has now
    /// (`MediaItem.replacedPhoto(after:)`).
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

                let labeledIDs = try Self.prepareItems(db, for: drafts)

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
                    let columns = Self.metadataColumns(for: draft.metadata)
                    let replacedPhoto = try labeledIDs[NameInFolder(draft)].flatMap {
                        try Self.fetchMediaItem(db, id: $0).replacedPhoto(after: draft)
                    }
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                folder_id, kind, display_name, canonical_name,
                                capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash,
                                other_name, replaced_size, replaced_hash,
                                replaced_modified_at, replaced_capture_date
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                                is_provisional = excluded.is_provisional,
                                replaced_size = excluded.replaced_size,
                                replaced_hash = excluded.replaced_hash,
                                replaced_modified_at = excluded.replaced_modified_at,
                                replaced_capture_date = excluded.replaced_capture_date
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
                            replacedPhoto?.fingerprint.fileSize,
                            Self.quickHash(of: replacedPhoto?.fingerprint),
                            replacedPhoto?.modifiedAt,
                            replacedPhoto?.captureDate,
                        ]
                    )
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Makes missing items present again if their files are back, and lets items
    /// whose file didn't change take over a time that differs by less than a
    /// second. The upsert compares times exactly, so it keeps their fingerprint.
    ///
    /// The unique name index covers only items that aren't missing, so this must
    /// happen before an upsert can find them. For the same reason, an item that
    /// took the place of one of them must become missing first.
    ///
    /// Returns the labeled items that the drafts describe. There are few, so the
    /// upsert reads the rest of their columns only for them.
    private static func prepareItems(
        _ db: Database,
        for drafts: [MediaItemDraft]
    ) throws -> [NameInFolder: Int64] {
        var labeledIDs: [NameInFolder: Int64] = [:]
        for (folderID, drafts) in Dictionary(grouping: drafts, by: \.folderID) {
            var known: [String: [KnownFile]] = [:]
            var labeled: Set<Int64> = []
            let names = Set(drafts.map { $0.path.canonicalName }).sorted()
            for start in stride(from: 0, to: names.count, by: 400) {
                let chunk = names[start..<min(start + 400, names.count)]
                for row in try Row.fetchAll(
                    db,
                    sql: itemsByNameSQL(nameCount: chunk.count),
                    arguments: [folderID] + StatementArguments(chunk)
                ) {
                    if row["is_labeled"] {
                        labeled.insert(row["id"])
                    }
                    known[row["canonical_name"], default: []].append(KnownFile(
                        itemID: row["id"],
                        isMissing: row["is_missing"],
                        fileSize: row["file_size"],
                        modifiedAt: row["modified_at"]
                    ))
                }
            }
            for draft in drafts {
                let sameName = known[draft.path.canonicalName] ?? []
                guard let owner = KnownFile.owner(
                    ofFileWithSize: draft.fileSize,
                    modifiedAt: draft.modifiedAt,
                    among: sameName
                ) else {
                    continue
                }
                if labeled.contains(owner.itemID) {
                    labeledIDs[NameInFolder(draft)] = owner.itemID
                }
                guard owner.isMissing || owner.modifiedAt != draft.modifiedAt,
                      owner.isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt) else {
                    continue
                }
                if owner.isMissing, let replaced = sameName.first(where: { !$0.isMissing }) {
                    try markMediaItemMissing(db, id: replaced.itemID)
                }
                try db.execute(
                    sql: "UPDATE media_items SET is_missing = 0, modified_at = ? WHERE id = ?",
                    arguments: [draft.modifiedAt, owner.itemID]
                )
            }
        }
        return labeledIDs
    }

    /// A name that at most one present item has.
    private struct NameInFolder: Hashable {
        let folderID: Int64
        let canonicalName: String

        init(_ draft: MediaItemDraft) {
            folderID = draft.folderID
            canonicalName = draft.path.canonicalName
        }
    }

    /// Finds a folder's items by name. Missing ones aren't in the unique name
    /// index, so this uses the one for sorting by name.
    static func itemsByNameSQL(nameCount: Int) -> String {
        let placeholders = Array(repeating: "?", count: nameCount).joined(separator: ",")
        return """
            SELECT id, canonical_name, is_missing, file_size, modified_at,
                color_label IS NOT NULL AS is_labeled
            FROM media_items
            WHERE folder_id = ? AND canonical_name IN (\(placeholders))
            """
    }
}
