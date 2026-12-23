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
    /// its ID, color label, date added and volume.
    public func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        do {
            return try dbQueue.write { db in
                guard let adopted = try Self.applyMissingMediaItemAdoption(
                    db: db,
                    item: item,
                    removingProvisionalID: nil
                ) else {
                    throw CatalogError.invalidMediaItem
                }
                return adopted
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
    ///
    /// Labels are compared as they are now, because the user can change them
    /// after the caller found the match. If the two can't be merged anymore, or
    /// the provisional item has another file by now, both items stay as they are,
    /// and the result leaves that adoption out.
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
                    if let adopted = try Self.applyMissingMediaItemAdoption(
                        db: db,
                        item: adoption.item,
                        removingProvisionalID: adoption.removeProvisionalID
                    ) {
                        results.append(adopted)
                    }
                }
                return results
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Returns nil without changing anything if the two items no longer match.
    private static func applyMissingMediaItemAdoption(
        db: Database,
        item: MediaItem,
        removingProvisionalID: Int64?
    ) throws -> MediaItem? {
        guard !item.isMissing, !item.isProvisional else {
            throw CatalogError.invalidMediaItem
        }
        let existing = try fetchMediaItem(db, id: item.id)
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
        var provisional: MediaItem?
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            let found = try fetchMediaItem(db, id: removingProvisionalID)
            // A provisional row may itself have been marked missing when a
            // later folder-open rescan found the path absent; reappearance and
            // scheduled adoption may still remove it. Its path may be spelled
            // differently, because that is still the same path (D4).
            guard found.isProvisional,
                  found.volumeID == item.volumeID,
                  found.path.canonicalKey == item.path.canonicalKey else {
                throw CatalogError.invalidMediaItem
            }
            provisional = found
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
            arguments: [item.folderID, item.path.canonicalName, item.id, excludedProvisionalID]
        ) ?? false {
            throw CatalogError.pathCollision(
                volumeID: item.volumeID,
                canonicalKey: item.path.canonicalKey
            )
        }
        if let provisional {
            guard provisional.fileSize == item.fileSize,
                  provisional.modifiedAt == item.modifiedAt,
                  provisional.contentFingerprint == item.contentFingerprint,
                  existing.canTakeOverLabel(of: provisional) else {
                return nil
            }
            try db.execute(
                sql: "DELETE FROM media_items WHERE id = ?",
                arguments: [provisional.id]
            )
        }
        // The label and the photo it belongs to come from the same item. If the
        // new item has the only label, the kept one takes over both.
        try saveFile(
            of: item,
            to: item.id,
            label: existing.colorLabel ?? provisional?.colorLabel,
            replacedPhoto: existing.colorLabel == nil ? provisional?.replacedPhoto : nil,
            isProvisional: false,
            db
        )
        return try fetchMediaItem(db, id: item.id)
    }

    /// Reads one item inside a transaction.
    static func fetchMediaItem(_ db: Database, id: Int64) throws -> MediaItem {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT \(mediaItemColumns) FROM media_items WHERE id = ?",
            arguments: [id]
        ) else {
            throw CatalogError.mediaItemNotFound(id)
        }
        var folders: [Int64: Folder] = [:]
        return try decodeMediaItem(row, db, folders: &folders)
    }

    /// Makes the item `id` present with the path and file of `item`. Its ID and
    /// date added stay.
    static func saveFile(
        of item: MediaItem,
        to id: Int64,
        label: Label?,
        replacedPhoto: ReplacedPhoto?,
        isProvisional: Bool,
        _ db: Database
    ) throws {
        let columns = metadataColumns(for: item.metadata)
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
                    replaced_modified_at = ?,
                    replaced_capture_date = ?,
                    color_label = ?,
                    is_missing = 0,
                    is_provisional = ?
                WHERE id = ?
                """,
            arguments: [
                item.folderID,
                item.kind.rawValue,
                item.displayName,
                item.path.canonicalName,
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
                replacedPhoto?.fingerprint.fileSize,
                quickHash(of: replacedPhoto?.fingerprint),
                replacedPhoto?.modifiedAt,
                replacedPhoto?.captureDate,
                label?.rawValue,
                isProvisional,
                id,
            ]
        )
    }

    /// Marks one item missing. An item that remembers a replaced photo stands for
    /// that photo again, so matching can follow it. It takes back everything that
    /// identifies the file, or else the replacement could bring the item back. The
    /// pixel size and the like belong to the replacement, so none are left.
    ///
    /// If the replacement couldn't be read, the item is a photo or video again. The
    /// name says which: only a file that was read has a capture date to remember.
    static func markMediaItemMissing(_ db: Database, id: Int64) throws {
        try markMediaItemsMissing(db, where: "id = ?", id)
    }

    /// The same for all items in a folder that are still present.
    static func markMediaItemsMissing(_ db: Database, inFolder folderID: Int64) throws {
        try markMediaItemsMissing(db, where: "folder_id = ? AND is_missing = 0", folderID)
    }

    private static func markMediaItemsMissing(
        _ db: Database,
        where condition: String,
        _ id: Int64
    ) throws {
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT id, display_name FROM media_items
                WHERE \(condition) AND kind = 'unsupported' AND replaced_size IS NOT NULL
                """,
            arguments: [id]
        ) {
            let kind = EntryClassifier.mediaKind(forFileName: row["display_name"])
            try db.execute(
                sql: "UPDATE media_items SET kind = ? WHERE id = ?",
                arguments: [kind.rawValue, row["id"] as Int64]
            )
        }
        try db.execute(
            sql: """
                UPDATE media_items SET
                    file_size = COALESCE(replaced_size, file_size),
                    modified_at = COALESCE(replaced_modified_at, modified_at),
                    quick_hash = COALESCE(replaced_hash, quick_hash),
                    capture_date = COALESCE(replaced_capture_date, capture_date),
                    width = CASE WHEN replaced_size IS NULL THEN width END,
                    height = CASE WHEN replaced_size IS NULL THEN height END,
                    orientation = CASE WHEN replaced_size IS NULL THEN orientation END,
                    duration_ms = CASE WHEN replaced_size IS NULL THEN duration_ms END,
                    codec = CASE WHEN replaced_size IS NULL THEN codec END,
                    replaced_size = NULL,
                    replaced_hash = NULL,
                    replaced_modified_at = NULL,
                    replaced_capture_date = NULL,
                    other_name = NULL,
                    is_missing = 1
                WHERE \(condition)
                """,
            arguments: [id]
        )
    }
}
