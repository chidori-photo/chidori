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

                // Find the missing items with the names in this batch, unless a
                // present item has taken their place.
                var missingIDs: [Int64] = []
                var namesByFolder: [Int64: Set<String>] = [:]
                for draft in drafts {
                    namesByFolder[draft.folderID, default: []].insert(Self.canonicalName(of: draft.path))
                }
                for (folderID, names) in namesByFolder {
                    let sortedNames = names.sorted()
                    var offset = 0
                    while offset < sortedNames.count {
                        let chunk = Array(sortedNames[offset..<min(offset + 400, sortedNames.count)])
                        var arguments: [(any DatabaseValueConvertible)?] = [folderID]
                        arguments.append(contentsOf: chunk)
                        let rows = try Row.fetchAll(
                            db,
                            sql: Self.itemsByNameSQL(nameCount: chunk.count),
                            arguments: StatementArguments(arguments)
                        )
                        var missingByName: [String: Int64] = [:]
                        for row in rows {
                            // Present items come last, so they win over a
                            // missing one with the same name. Assigning nil
                            // removes the name from the dictionary.
                            missingByName[row["canonical_name"]] = row["is_missing"] ? row["id"] : nil
                        }
                        missingIDs.append(contentsOf: missingByName.values)
                        offset += chunk.count
                    }
                }

                // The unique name index covers only items that aren't missing,
                // so an item that comes back must be present again before the
                // upsert below can find it.
                for id in missingIDs {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 0 WHERE id = ?",
                        arguments: [id]
                    )
                }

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
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                folder_id, kind, display_name, canonical_name,
                                random_key, capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash,
                                other_name
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                                is_provisional = excluded.is_provisional
                            """,
                        arguments: [
                            draft.folderID,
                            draft.kind.rawValue,
                            draft.displayName,
                            Self.canonicalName(of: draft.path),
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
                            Self.quickHash(of: draft.contentFingerprint),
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

    /// Finds a folder's items by name, with missing ones first. Those aren't in
    /// the unique name index, so this uses the one for sorting by name.
    static func itemsByNameSQL(nameCount: Int) -> String {
        let placeholders = Array(repeating: "?", count: nameCount).joined(separator: ",")
        return """
            SELECT id, canonical_name, is_missing
            FROM media_items
            WHERE folder_id = ? AND canonical_name IN (\(placeholders))
            ORDER BY is_missing DESC, id
            """
    }
}
