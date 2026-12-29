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
            try dbQueue.write { try markMediaItemsMissing($0, ids: ids) }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Replaces a missing item's path, metadata and fingerprint while keeping
    /// its ID, color label, rating, keywords, date added and volume.
    public func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        do {
            return try dbQueue.write { db in
                guard let adopted = try applyMissingMediaItemAdoption(
                    db: db,
                    item: item,
                    removingProvisionalID: nil,
                    mayMoveAnnotations: true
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
    /// Labels and ratings are compared as they are now, because the user can change them
    /// after the caller found the match. If the two can't be merged anymore, one of them got
    /// something and the caller didn't look for that (`mayMoveAnnotations`), or
    /// the provisional item has another file by now, both items stay as they are,
    /// and the result leaves that adoption out. An adopted item gets the keywords of
    /// both.
    public func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        do {
            return try dbQueue.write { db in
                try markMediaItemsMissing(db, ids: markingMissingIDs)
                var results: [MediaItem] = []
                results.reserveCapacity(adoptions.count)
                for adoption in adoptions {
                    if let adopted = try applyMissingMediaItemAdoption(
                        db: db,
                        item: adoption.item,
                        removingProvisionalID: adoption.removeProvisionalID,
                        mayMoveAnnotations: adoption.mayMoveAnnotations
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
    private func applyMissingMediaItemAdoption(
        db: Database,
        item: MediaItem,
        removingProvisionalID: Int64?,
        mayMoveAnnotations: Bool
    ) throws -> MediaItem? {
        guard !item.isMissing, !item.isProvisional else {
            throw CatalogError.invalidMediaItem
        }
        let existing = try Self.fetchMediaItem(db, id: item.id)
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
        try folder.checkContentsCanBePresent()
        var provisional: MediaItem?
        if let removingProvisionalID {
            guard removingProvisionalID != item.id else {
                throw CatalogError.invalidMediaItem
            }
            let found = try Self.fetchMediaItem(db, id: removingProvisionalID)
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
                  provisional.contentFingerprint == item.contentFingerprint else {
                return nil
            }
        }
        guard mayMoveAnnotations || !existing.isAnnotated && provisional?.isAnnotated != true else {
            return nil
        }
        // What the user added comes from the two items in the catalog, never from `item`.
        guard let adopted = existing.takingOver(item.withAnnotations(of: provisional)) else {
            return nil
        }
        if let provisional {
            let keywordIDs = try Self.handOverKeywords(db, from: provisional.id, to: item.id)
            // Only once it is saved, and still before the next transaction can begin.
            db.afterNextTransaction { _ in
                self.matches.withLock {
                    $0.add(
                        toItem: item.id, label: provisional.colorLabel, rating: provisional.rating,
                        keywordIDs: keywordIDs)
                }
            }
            // SQLite refuses to delete an item with a label or rating. Only what `adopted` has too,
            // which is saved below, comes off. If a mistake left something out, the delete fails
            // and nothing changes.
            try db.execute(
                sql: """
                    UPDATE media_items SET
                        color_label = iif(color_label IS ?, NULL, color_label),
                        rating = iif(rating = ?, 0, rating)
                    WHERE id = ? AND (color_label IS NOT NULL OR rating <> 0)
                    """,
                arguments: [adopted.colorLabel?.rawValue, adopted.rating.stored, provisional.id]
            )
            try db.execute(
                sql: "DELETE FROM media_items WHERE id = ?",
                arguments: [provisional.id]
            )
        }
        let columns = Self.metadataColumns(for: adopted.metadata)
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
                    color_label = ?,
                    rating = ?,
                    \(Self.isPresentAgainSQL),
                    is_provisional = ?
                WHERE id = ?
                """,
            arguments: [
                adopted.folderID,
                adopted.kind.rawValue,
                adopted.displayName,
                adopted.path.canonicalName,
                columns.captureDate,
                columns.width,
                columns.height,
                columns.orientation,
                columns.durationMilliseconds,
                columns.codec,
                adopted.fileSize,
                adopted.modifiedAt,
                Self.quickHash(of: adopted.contentFingerprint),
                adopted.otherName,
                adopted.colorLabel?.rawValue,
                adopted.rating.stored,
                adopted.isProvisional,
                adopted.id,
            ]
        )
        return try Self.fetchMediaItem(db, id: adopted.id)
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

    /// Reads the items as they are now, in the order of `shown`, and throws if one isn't
    /// where the window showed it, with the same file. What the user does to a photo in
    /// the window calls this in the transaction that writes, so it never reaches
    /// another photo.
    static func fetchItemsStillInPlace(_ db: Database, _ shown: [MediaItem]) throws -> [MediaItem] {
        let found = try fetchMediaItems(db, ids: Set(shown.map(\.id)).sorted())
        let items = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        return try shown.map { shown in
            guard let item = items[shown.id] else {
                throw CatalogError.mediaItemNotFound(shown.id)
            }
            guard item.isStillInPlace(shown) else {
                throw CatalogError.mediaItemMoved(shown.id)
            }
            return item
        }
    }

    /// Marks items missing. They keep everything they say about their files.
    ///
    /// Throws `CatalogError.mediaItemNotFound` for an unknown ID, which has to roll back
    /// the transaction of the caller.
    func markMediaItemsMissing(_ db: Database, ids: [Int64]) throws {
        // SQLite reads the SQL only once for all of them.
        let update = try db.makeStatement(sql: Self.markMissingSQL + " WHERE id = ?")
        let now = clock.nowMilliseconds()
        for id in ids {
            try update.execute(arguments: [now, id])
            // Counts the row also if the item was already missing.
            guard db.changesCount == 1 else {
                throw CatalogError.mediaItemNotFound(id)
            }
        }
    }

    /// The same for all items in a folder that are still present.
    func markMediaItemsMissing(_ db: Database, inFolder folderID: Int64) throws {
        try db.execute(
            sql: Self.markMissingSQL + " WHERE folder_id = ? AND is_missing = 0",
            arguments: [clock.nowMilliseconds(), folderID]
        )
    }

    /// Every item goes missing with this. The first argument is the time now.
    ///
    /// The time is always after the last full rescan, also if the clock was set back since,
    /// because the next one looks for these items (`missingItemsToFollowSQL`). An
    /// item that is missing already keeps its time, or none.
    private static let markMissingSQL = """
        UPDATE media_items SET
            other_name = NULL,
            missing_since = iif(is_missing, missing_since,
                max(?, (SELECT ifnull(max(last_full_rescan_at) + 1, 0) FROM volumes))),
            is_missing = 1
        """

    /// Every item that is there again is saved with this.
    static let isPresentAgainSQL = "is_missing = 0, missing_since = NULL"
}
