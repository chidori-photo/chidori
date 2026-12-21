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
    /// fields and preserve ID, random key, date added and (while size and
    /// modification time are unchanged) the cached quick fingerprint. A
    /// canonical path collision with a different display spelling is rejected
    /// instead of silently merging two files.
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
                                SELECT id, volume_id, parent_id, display_name, display_path,
                                       canonical_key, index_state, color_label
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

                // Preload existing display spellings for canonical keys in this
                // batch so a case/Unicode collision is rejected with a typed
                // pathCollision error instead of rewriting an existing row.
                var knownDisplayPaths: [CanonicalPathKey: [Unicode.Scalar]] = [:]
                var keysByVolume: [Int64: Set<String>] = [:]
                for draft in drafts {
                    keysByVolume[draft.volumeID, default: []].insert(draft.path.canonicalKey)
                }
                for (volumeID, keys) in keysByVolume {
                    let sortedKeys = keys.sorted()
                    var offset = 0
                    while offset < sortedKeys.count {
                        let chunk = Array(sortedKeys[offset..<min(offset + 400, sortedKeys.count)])
                        let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                        var arguments: [(any DatabaseValueConvertible)?] = [volumeID]
                        arguments.append(contentsOf: chunk)
                        let rows = try Row.fetchAll(
                            db,
                            sql: """
                                SELECT canonical_key, display_path FROM media_items
                                WHERE volume_id = ? AND canonical_key IN (\(placeholders))
                                """,
                            arguments: StatementArguments(arguments)
                        )
                        for row in rows {
                            let canonicalKey: String = row["canonical_key"]
                            let displayPath: String = row["display_path"]
                            knownDisplayPaths[
                                CanonicalPathKey(volumeID: volumeID, canonicalKey: canonicalKey)
                            ] = Array(displayPath.unicodeScalars)
                        }
                        offset += chunk.count
                    }
                }

                for draft in drafts {
                    let key = CanonicalPathKey(
                        volumeID: draft.volumeID,
                        canonicalKey: draft.path.canonicalKey
                    )
                    let draftScalars = Array(draft.path.displayPath.unicodeScalars)
                    if let existingDisplayScalars = knownDisplayPaths[key] {
                        guard existingDisplayScalars == draftScalars else {
                            throw CatalogError.pathCollision(
                                volumeID: draft.volumeID,
                                canonicalKey: draft.path.canonicalKey
                            )
                        }
                    } else {
                        knownDisplayPaths[key] = draftScalars
                    }
                    let columns = Self.metadataColumns(for: draft.metadata)
                    try db.execute(
                        sql: """
                            INSERT INTO media_items (
                                root_id, volume_id, folder_id, kind, display_name,
                                display_path, canonical_key, random_key, capture_date,
                                width, height, orientation, duration_ms, codec,
                                file_size, modified_at, date_added, is_provisional, quick_hash
                            ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                            ON CONFLICT (volume_id, canonical_key) DO UPDATE SET
                                quick_hash = CASE
                                    WHEN media_items.file_size <> excluded.file_size
                                        OR media_items.modified_at <> excluded.modified_at
                                    THEN excluded.quick_hash
                                    WHEN excluded.quick_hash IS NOT NULL
                                    THEN excluded.quick_hash
                                    ELSE media_items.quick_hash
                                END,
                                folder_id = excluded.folder_id,
                                kind = excluded.kind,
                                capture_date = excluded.capture_date,
                                width = excluded.width,
                                height = excluded.height,
                                orientation = excluded.orientation,
                                duration_ms = excluded.duration_ms,
                                codec = excluded.codec,
                                file_size = excluded.file_size,
                                modified_at = excluded.modified_at,
                                is_missing = 0,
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
