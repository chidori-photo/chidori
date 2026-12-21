import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item reads, writes, missing state and rename/move adoption for `CatalogDatabase`.
extension CatalogDatabase {
    /// Returns IDs for one folder in canonical-path then item-ID order using
    /// the covering folder/canonical index, without decoding model objects.
    public func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                _ = try Self.decodeFolder(folderRow)
                return try Int64.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM media_items
                        WHERE folder_id = ?
                        ORDER BY canonical_key, id
                        """,
                    arguments: [folderID]
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads media items by catalog ID in bounded chunks, validating each
    /// row and its containing folder as stored data.
    public func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        let uniqueIDs = Array(Set(ids.filter { $0 > 0 })).sorted()
        guard !uniqueIDs.isEmpty else {
            return []
        }
        do {
            return try dbQueue.read { db in
                var byID: [Int64: MediaItem] = [:]
                var folders: [Int64: Folder] = [:]
                var start = 0
                while start < uniqueIDs.count {
                    let end = min(start + 400, uniqueIDs.count)
                    let chunk = Array(uniqueIDs[start..<end])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, volume_id, folder_id, kind, display_name, display_path,
                                   canonical_key, random_key, capture_date, width, height,
                                   orientation, duration_ms, codec, file_size, modified_at,
                                   date_added, quick_hash, is_missing, is_provisional
                            FROM media_items
                            WHERE id IN (\(placeholders))
                            ORDER BY id
                            """,
                        arguments: StatementArguments(chunk)
                    )
                    for row in rows {
                        let item = try Self.decodeMediaItem(row)
                        let folder: Folder
                        if let cached = folders[item.folderID] {
                            folder = cached
                        } else {
                            guard let folderRow = try Row.fetchOne(
                                db,
                                sql: """
                                    SELECT id, volume_id, parent_id, display_name, display_path,
                                           canonical_key, index_state
                                    FROM folders WHERE id = ? LIMIT 1
                                    """,
                                arguments: [item.folderID]
                            ) else {
                                throw CatalogError.invalidStoredData
                            }
                            let decoded = try Self.decodeFolder(folderRow)
                            folders[item.folderID] = decoded
                            folder = decoded
                        }
                        guard item.folderID == folder.id,
                              item.volumeID == folder.volumeID,
                              item.path.isDirectChild(of: folder.path) else {
                            throw CatalogError.invalidStoredData
                        }
                        byID[item.id] = item
                    }
                    start = end
                }
                return byID.values.sorted { $0.id < $1.id }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads every media item in a folder ordered by stable ID, validating
    /// stored metadata/path consistency instead of repairing corrupt rows.
    public func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                let folder = try Self.decodeFolder(folderRow)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, volume_id, folder_id, kind, display_name, display_path,
                               canonical_key, random_key, capture_date, width, height,
                               orientation, duration_ms, codec, file_size, modified_at,
                               date_added, quick_hash, is_missing, is_provisional
                        FROM media_items WHERE folder_id = ? ORDER BY id
                        """,
                    arguments: [folderID]
                )
                return try rows.map { row in
                    let item = try Self.decodeMediaItem(row)
                    // Stored items must still belong to this exact folder path;
                    // a mismatched parent folder is corrupt stored data.
                    guard item.folderID == folderID,
                          item.path.isDirectChild(of: folder.path) else {
                        throw CatalogError.invalidStoredData
                    }
                    return item
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Marks existing media items missing in one transaction.
    ///
    /// Every ID must resolve before any change is kept; an unknown ID throws
    /// `CatalogError.mediaItemNotFound` and rolls back the whole batch.
    public func markMediaItemsMissing(ids: [Int64]) throws {
        guard !ids.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                for id in ids {
                    guard try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?)",
                        arguments: [id]
                    ) ?? false else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                }
                for id in ids {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?",
                        arguments: [id]
                    )
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Replaces a missing item's path, metadata and fingerprint while keeping
    /// its ID, random key, date added and volume.
    public func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        do {
            return try dbQueue.write { db in
                try Self.applyMissingMediaItemAdoption(
                    db: db,
                    item: item,
                    removingProvisionalID: nil
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Atomically marks items missing, removes matched provisional rows and
    /// adopts missing items at their new paths. Any validation failure rolls
    /// back every change in the call.
    public func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        do {
            return try dbQueue.write { db in
                for id in markingMissingIDs {
                    guard try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM media_items WHERE id = ?)",
                        arguments: [id]
                    ) ?? false else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                }
                for id in markingMissingIDs {
                    try db.execute(
                        sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?",
                        arguments: [id]
                    )
                }
                var results: [MediaItem] = []
                results.reserveCapacity(adoptions.count)
                for adoption in adoptions {
                    results.append(try Self.applyMissingMediaItemAdoption(
                        db: db,
                        item: adoption.item,
                        removingProvisionalID: adoption.removeProvisionalID
                    ))
                }
                return results
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private static func applyMissingMediaItemAdoption(
        db: Database,
        item: MediaItem,
        removingProvisionalID: Int64?
    ) throws -> MediaItem {
        guard !item.isMissing, !item.isProvisional else {
            throw CatalogError.invalidMediaItem
        }
        guard let existingRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, folder_id, kind, display_name, display_path,
                       canonical_key, random_key, capture_date, width, height,
                       orientation, duration_ms, codec, file_size, modified_at,
                       date_added, quick_hash, is_missing, is_provisional
                FROM media_items WHERE id = ? LIMIT 1
                """,
            arguments: [item.id]
        ) else {
            throw CatalogError.mediaItemNotFound(item.id)
        }
        let existing = try Self.decodeMediaItem(existingRow)
        guard existing.isMissing else {
            throw CatalogError.mediaItemNotMissing(item.id)
        }
        guard item.volumeID == existing.volumeID,
              item.randomKey == existing.randomKey,
              item.dateAdded == existing.dateAdded else {
            throw CatalogError.invalidMediaItem
        }
        guard let folderRow = try Row.fetchOne(
            db,
            sql: """
                SELECT id, volume_id, parent_id, display_name, display_path,
                       canonical_key, index_state
                FROM folders WHERE id = ? LIMIT 1
                """,
            arguments: [item.folderID]
        ) else {
            throw CatalogError.folderNotFound(item.folderID)
        }
        let folder = try Self.decodeFolder(folderRow)
        guard folder.volumeID == item.volumeID,
              item.path.isDirectChild(of: folder.path) else {
            throw CatalogError.invalidMediaItem
        }
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT id, volume_id, folder_id, kind, display_name, display_path,
                           canonical_key, random_key, capture_date, width, height,
                           orientation, duration_ms, codec, file_size, modified_at,
                           date_added, quick_hash, is_missing, is_provisional
                    FROM media_items WHERE id = ? LIMIT 1
                    """,
                arguments: [removingProvisionalID]
            ) else {
                throw CatalogError.mediaItemNotFound(removingProvisionalID)
            }
            let provisional = try Self.decodeMediaItem(row)
            // A provisional row may itself have been marked missing when a
            // later folder-open rescan found the path absent; reappearance and
            // scheduled adoption may still remove it. Only the display
            // spelling must agree, matching D4 canonical collision rules.
            guard provisional.isProvisional,
                  provisional.volumeID == item.volumeID,
                  provisional.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
            guard provisional.path.hasSameDisplaySpelling(as: item.path) else {
                throw CatalogError.pathCollision(
                    volumeID: item.volumeID,
                    canonicalKey: item.path.canonicalKey
                )
            }
        }
        let excludedProvisionalID = removingProvisionalID ?? -1
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM media_items
                    WHERE volume_id = ? AND canonical_key = ?
                      AND id <> ? AND id <> ?
                )
                """,
            arguments: [item.volumeID, item.path.canonicalKey, item.id, excludedProvisionalID]
        ) ?? false {
            throw CatalogError.pathCollision(
                volumeID: item.volumeID,
                canonicalKey: item.path.canonicalKey
            )
        }
        if let removingProvisionalID {
            try db.execute(
                sql: "DELETE FROM media_items WHERE id = ?",
                arguments: [removingProvisionalID]
            )
        }

        let columns = Self.metadataColumns(for: item.metadata)
        try db.execute(
            sql: """
                UPDATE media_items SET
                    folder_id = ?,
                    kind = ?,
                    display_name = ?,
                    display_path = ?,
                    canonical_key = ?,
                    capture_date = ?,
                    width = ?,
                    height = ?,
                    orientation = ?,
                    duration_ms = ?,
                    codec = ?,
                    file_size = ?,
                    modified_at = ?,
                    quick_hash = ?,
                    is_missing = 0,
                    is_provisional = 0
                WHERE id = ?
                """,
            arguments: [
                item.folderID,
                item.kind.rawValue,
                item.displayName,
                item.path.displayPath,
                item.path.canonicalKey,
                columns.captureDate,
                columns.width,
                columns.height,
                columns.orientation,
                columns.durationMilliseconds,
                columns.codec,
                item.fileSize,
                item.modifiedAt,
                item.contentFingerprint?.sha256,
                item.id,
            ]
        )
        return item
    }

    private static func metadataColumns(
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
                                       canonical_key, index_state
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

    /// Validates and decodes one stored media item row.
    private static func decodeMediaItem(_ row: Row) throws -> MediaItem {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let folderID: Int64 = row["folder_id"]
        let kindRaw: String = row["kind"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let randomRaw: Int64 = row["random_key"]
        let captureDate: Int64? = row["capture_date"]
        let width: Int? = row["width"]
        let height: Int? = row["height"]
        let orientationRaw: Int? = row["orientation"]
        let durationMilliseconds: Int64? = row["duration_ms"]
        let codec: String? = row["codec"]
        let fileSize: Int64 = row["file_size"]
        let modifiedAt: Int64 = row["modified_at"]
        let dateAdded: Int64 = row["date_added"]
        let quickHash: String? = row["quick_hash"]
        let isMissingValue: DatabaseValue = row["is_missing"]
        guard let isMissingRaw = Int.fromDatabaseValue(isMissingValue),
              isMissingRaw == 0 || isMissingRaw == 1 else {
            throw CatalogError.invalidStoredData
        }
        let isProvisionalValue: DatabaseValue = row["is_provisional"]
        guard let isProvisionalRaw = Int.fromDatabaseValue(isProvisionalValue),
              isProvisionalRaw == 0 || isProvisionalRaw == 1 else {
            throw CatalogError.invalidStoredData
        }

        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        guard id > 0,
              volumeID > 0,
              folderID > 0,
              fileSize >= 0,
              path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              let kind = MediaKind(rawValue: kindRaw),
              let randomKey = RandomKey(randomRaw) else {
            throw CatalogError.invalidStoredData
        }

        let metadata: TechnicalMetadata
        switch kind {
        case .photo:
            guard durationMilliseconds == nil, codec == nil else {
                throw CatalogError.invalidStoredData
            }
            let orientation: PhotoOrientation?
            if let orientationRaw {
                guard let decoded = PhotoOrientation(rawValue: orientationRaw) else {
                    throw CatalogError.invalidStoredData
                }
                orientation = decoded
            } else {
                orientation = nil
            }
            do {
                metadata = .photo(try PhotoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    orientation: orientation
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .video:
            guard orientationRaw == nil else {
                throw CatalogError.invalidStoredData
            }
            do {
                metadata = .video(try VideoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    durationMilliseconds: durationMilliseconds,
                    codec: codec
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .unsupported:
            guard captureDate == nil,
                  width == nil,
                  height == nil,
                  orientationRaw == nil,
                  durationMilliseconds == nil,
                  codec == nil else {
                throw CatalogError.invalidStoredData
            }
            metadata = .unsupported
        }

        let fingerprint: ContentFingerprint?
        if let quickHash {
            do {
                fingerprint = try ContentFingerprint(fileSize: fileSize, sha256: quickHash)
            } catch {
                throw CatalogError.invalidStoredData
            }
        } else {
            fingerprint = nil
        }

        do {
            return try MediaItem(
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
                contentFingerprint: fingerprint,
                isMissing: isMissingRaw == 1,
                isProvisional: isProvisionalRaw == 1
            )
        } catch {
            throw CatalogError.invalidStoredData
        }
    }

}
