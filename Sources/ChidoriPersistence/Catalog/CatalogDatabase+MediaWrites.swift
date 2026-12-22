import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item missing state and rename/move adoption for `CatalogDatabase`.
extension CatalogDatabase {
    /// Marks existing media items missing in one transaction.
    ///
    /// Their second names are forgotten, because no listing shows them anymore.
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
                    try Self.markMediaItemMissing(db, id: id)
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Replaces a missing item's path, metadata and fingerprint while keeping
    /// its ID, date added and volume.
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
                    try Self.markMediaItemMissing(db, id: id)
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
                SELECT \(Self.mediaItemColumns)
                FROM media_items WHERE id = ? LIMIT 1
                """,
            arguments: [item.id]
        ) else {
            throw CatalogError.mediaItemNotFound(item.id)
        }
        var folders: [Int64: Folder] = [:]
        let existing = try Self.decodeMediaItem(existingRow, db, folders: &folders)
        guard existing.isMissing else {
            throw CatalogError.mediaItemNotMissing(item.id)
        }
        guard item.volumeID == existing.volumeID,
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
                    SELECT \(Self.mediaItemColumns)
                    FROM media_items WHERE id = ? LIMIT 1
                    """,
                arguments: [removingProvisionalID]
            ) else {
                throw CatalogError.mediaItemNotFound(removingProvisionalID)
            }
            let provisional = try Self.decodeMediaItem(row, db, folders: &folders)
            // A provisional row may itself have been marked missing when a
            // later folder-open rescan found the path absent; reappearance and
            // scheduled adoption may still remove it. Its path may be spelled
            // differently, because that is still the same path (D4).
            guard provisional.isProvisional,
                  provisional.volumeID == item.volumeID,
                  provisional.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
        }
        // Missing items may share the name (decision 0017).
        let excludedProvisionalID = removingProvisionalID ?? -1
        if try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM media_items
                    WHERE folder_id = ? AND canonical_name = ? AND is_missing = 0
                      AND id <> ? AND id <> ?
                )
                """,
            arguments: [item.folderID, canonicalName(of: item.path), item.id, excludedProvisionalID]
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
        // The adopted item is the same catalog identity, so any user color
        // label survives a rename/move adoption. If the new item has the only
        // label, the kept identity takes it over. Two different labels are
        // never merged (D17). An earlier fingerprint belongs to the missing
        // identity too, unless the adopted item carries a newer one.
        if let existingLabel = existing.colorLabel, let incomingLabel = item.colorLabel,
           existingLabel != incomingLabel {
            throw CatalogError.invalidMediaItem
        }
        let label = existing.colorLabel ?? item.colorLabel
        let replaced = item.replacedFingerprint ?? existing.replacedFingerprint
        try db.execute(
            sql: """
                UPDATE media_items SET
                    folder_id = ?,
                    kind = ?,
                    display_name = ?,
                    canonical_name = ?,
                    capture_date = ?,
                    width = ?,
                    height = ?,
                    orientation = ?,
                    duration_ms = ?,
                    codec = ?,
                    file_size = ?,
                    modified_at = ?,
                    quick_hash = ?,
                    other_name = ?,
                    replaced_size = ?,
                    replaced_hash = ?,
                    color_label = ?,
                    is_missing = 0,
                    is_provisional = 0
                WHERE id = ?
                """,
            arguments: [
                item.folderID,
                item.kind.rawValue,
                item.displayName,
                canonicalName(of: item.path),
                columns.captureDate,
                columns.width,
                columns.height,
                columns.orientation,
                columns.durationMilliseconds,
                columns.codec,
                item.fileSize,
                item.modifiedAt,
                quickHash(of: item.contentFingerprint),
                item.otherName,
                replaced?.fileSize,
                quickHash(of: replaced),
                label?.rawValue,
                item.id,
            ]
        )
        return item
            .withColorLabel(label)
            .withReplacedFingerprintWithoutClearingLabel(replaced)
    }

    /// Marks one item missing. An item that remembers an earlier fingerprint
    /// takes it back as its own, so matching can follow its photo.
    static func markMediaItemMissing(_ db: Database, id: Int64) throws {
        try db.execute(
            sql: """
                UPDATE media_items SET
                    file_size = CASE
                        WHEN replaced_hash IS NOT NULL THEN replaced_size
                        ELSE file_size
                    END,
                    quick_hash = CASE
                        WHEN replaced_hash IS NOT NULL THEN replaced_hash
                        ELSE quick_hash
                    END,
                    replaced_size = NULL,
                    replaced_hash = NULL,
                    is_missing = 1,
                    other_name = NULL
                WHERE id = ?
                """,
            arguments: [id]
        )
    }
}
