import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item missing state and rename/move adoption for `CatalogDatabase`.
extension CatalogDatabase {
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
                       date_added, quick_hash, is_missing, is_provisional, color_label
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
                SELECT \(Self.folderColumns)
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
                           date_added, quick_hash, is_missing, is_provisional, color_label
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
        // Looked up by folder, because the index on the whole path leaves out
        // missing items. All items at one path are in the same folder.
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM media_items
                    WHERE folder_id = ? AND canonical_key = ?
                      AND id <> ? AND id <> ?
                )
                """,
            arguments: [item.folderID, item.path.canonicalKey, item.id, excludedProvisionalID]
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
        // The adopted item is the same catalog identity, so any user color
        // label survives a rename/move adoption.
        return item.withColorLabel(existing.colorLabel)
    }
}
