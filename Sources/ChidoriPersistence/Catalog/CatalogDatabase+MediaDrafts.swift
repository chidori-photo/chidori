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
    /// New canonical paths get fresh IDs. Existing paths update technical
    /// fields (of the item that isn't missing, if several share the path, or
    /// else of the newest missing one, which is then no longer missing) and
    /// preserve ID, random key, date added and (while size and
    /// modification time are unchanged) the cached quick fingerprint. They take
    /// over the draft's spelling of the path, because it is still the same path
    /// (D4). Two spellings of one path in the same batch are rejected instead of
    /// silently merging two files.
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

                // Find the missing items at the paths in this batch, unless a
                // present item has taken their place.
                //
                // Looked up by folder, because the index on the whole path
                // leaves out missing items. All items at one path are in the
                // same folder.
                var missingIDs: [CanonicalPathKey: Int64] = [:]
                var keysByFolder: [Int64: Set<String>] = [:]
                for draft in drafts {
                    keysByFolder[draft.folderID, default: []].insert(draft.path.canonicalKey)
                }
                for (folderID, keys) in keysByFolder {
                    let sortedKeys = keys.sorted()
                    var offset = 0
                    while offset < sortedKeys.count {
                        let chunk = Array(sortedKeys[offset..<min(offset + 400, sortedKeys.count)])
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        var arguments: [(any DatabaseValueConvertible)?] = [folderID]
                        arguments.append(contentsOf: chunk)
                        let rows = try Row.fetchAll(
                            db,
                            sql: """
                                SELECT id, volume_id, canonical_key, is_missing
                                FROM media_items
                                WHERE folder_id = ? AND canonical_key IN (\(placeholders))
                                ORDER BY is_missing DESC, id
                                """,
                            arguments: StatementArguments(arguments)
                        )
                        for row in rows {
                            let key = CanonicalPathKey(
                                volumeID: row["volume_id"],
                                canonicalKey: row["canonical_key"]
                            )
                            // Present items come last, so they win over a
                            // missing one at the same path. Assigning nil
                            // removes the key from the dictionary.
                            missingIDs[key] = row["is_missing"] ? row["id"] : nil
                        }
                        offset += chunk.count
                    }
                }

                // The unique path index covers only items that aren't missing,
                // so an item that comes back must be present again before the
                // upsert below can find it.
                for id in missingIDs.values {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 0 WHERE id = ?",
                        arguments: [id]
                    )
                }

                var batchPaths: [CanonicalPathKey: RelativePath] = [:]
                for draft in drafts {
                    let key = CanonicalPathKey(
                        volumeID: draft.volumeID,
                        canonicalKey: draft.path.canonicalKey
                    )
                    if let earlier = batchPaths.updateValue(draft.path, forKey: key),
                       !earlier.hasSameDisplaySpelling(as: draft.path) {
                        throw CatalogError.pathCollision(
                            volumeID: draft.volumeID,
                            canonicalKey: draft.path.canonicalKey
                        )
                    }
                    let columns = Self.metadataColumns(for: draft.metadata)
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                root_id, volume_id, folder_id, kind, display_name,
                                display_path, canonical_key, random_key, capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash,
                                other_name
                            ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT (volume_id, canonical_key) WHERE is_missing = 0
                            DO UPDATE SET
                                quick_hash = CASE
                                    WHEN media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at
                                    THEN excluded.quick_hash
                                    WHEN excluded.quick_hash IS NOT NULL
                                    THEN excluded.quick_hash
                                    ELSE media_items.quick_hash
                                END,
                                folder_id = excluded.folder_id,
                                display_name = excluded.display_name,
                                display_path = excluded.display_path,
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
                            draft.volumeID,
                            draft.folderID,
                            draft.kind.rawValue,
                            draft.displayName,
                            draft.path.displayPath,
                            draft.path.canonicalKey,
                            draft.randomKey.rawValue,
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
                            draft.contentFingerprint?.sha256,
                            draft.otherName,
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

    private struct CanonicalPathKey: Hashable {
        let volumeID: Int64
        let canonicalKey: String
    }
}
