import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Whole-library queries and replacement swaps for move matching (#109, #128).
extension CatalogDatabase {
    /// All media items with a given file size, using the file size index.
    public func mediaItems(fileSize: Int64) throws -> [MediaItem] {
        guard fileSize >= 0 else {
            return []
        }
        do {
            return try dbQueue.read { db in
                var folders: [Int64: Folder] = [:]
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.mediaItemColumns)
                        FROM media_items
                        WHERE file_size = ?
                        ORDER BY id
                        """,
                    arguments: [fileSize]
                )
                return try rows.map { try Self.decodeMediaItem($0, db, folders: &folders) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// All provisional items, using the partial provisional index.
    public func provisionalMediaItems() throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                var folders: [Int64: Folder] = [:]
                // No ORDER BY: ordering by id would make SQLite scan the whole
                // table instead of the partial provisional index. There are
                // few provisional items, so they are sorted after decoding.
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.mediaItemColumns)
                        FROM media_items
                        WHERE is_provisional = 1
                        """
                )
                return try rows
                    .map { try Self.decodeMediaItem($0, db, folders: &folders) }
                    .sorted { $0.id < $1.id }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Items that remember an earlier fingerprint, using the replaced index.
    public func mediaItems(withReplacedFingerprint fingerprint: ContentFingerprint) throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                var folders: [Int64: Folder] = [:]
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.mediaItemColumns)
                        FROM media_items
                        WHERE replaced_size = ? AND replaced_hash = ?
                        ORDER BY id
                        """,
                    arguments: [fingerprint.fileSize, Self.quickHash(of: fingerprint)]
                )
                return try rows.map { try Self.decodeMediaItem($0, db, folders: &folders) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Swaps a labeled present item with a provisional item. The labeled item
    /// follows the old photo to the provisional item's path. The provisional
    /// item takes over the replacement at the labeled item's old path and
    /// stays provisional. Labels, IDs and dates added stay with their rows.
    public func swapReplacedMediaItems(oldItemID: Int64, provisionalItemID: Int64) throws {
        do {
            try dbQueue.write { db in
                guard oldItemID != provisionalItemID else {
                    throw CatalogError.invalidMediaItem
                }
                var folders: [Int64: Folder] = [:]
                func load(_ id: Int64) throws -> MediaItem {
                    guard let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT \(Self.mediaItemColumns)
                            FROM media_items WHERE id = ? LIMIT 1
                            """,
                        arguments: [id]
                    ) else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                    return try Self.decodeMediaItem(row, db, folders: &folders)
                }
                let old = try load(oldItemID)
                let provisional = try load(provisionalItemID)
                guard !old.isMissing, !old.isProvisional, old.colorLabel != nil,
                      old.replacedFingerprint != nil,
                      provisional.isProvisional, !provisional.isMissing,
                      old.volumeID == provisional.volumeID else {
                    throw CatalogError.invalidMediaItem
                }
                if let oldLabel = old.colorLabel, let newLabel = provisional.colorLabel,
                   oldLabel != newLabel {
                    throw CatalogError.invalidMediaItem
                }

                let oldColumns = Self.metadataColumns(for: old.metadata)
                let provisionalColumns = Self.metadataColumns(for: provisional.metadata)

                // Free the old path first, then move the provisional row to it.
                // Finally the old row can take the provisional path, which is
                // then free. All of it is one transaction.
                try db.execute(
                    sql: "UPDATE media_items SET is_missing = 1, other_name = NULL WHERE id = ?",
                    arguments: [old.id]
                )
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
                            is_missing = 0,
                            is_provisional = 1
                        WHERE id = ?
                        """,
                    arguments: [
                        old.folderID,
                        old.kind.rawValue,
                        old.displayName,
                        Self.canonicalName(of: old.path),
                        oldColumns.captureDate,
                        oldColumns.width,
                        oldColumns.height,
                        oldColumns.orientation,
                        oldColumns.durationMilliseconds,
                        oldColumns.codec,
                        old.fileSize,
                        old.modifiedAt,
                        Self.quickHash(of: old.contentFingerprint),
                        old.otherName,
                        provisional.id,
                    ]
                )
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
                            is_missing = 0,
                            is_provisional = 0,
                            replaced_size = NULL,
                            replaced_hash = NULL
                        WHERE id = ?
                        """,
                    arguments: [
                        provisional.folderID,
                        provisional.kind.rawValue,
                        provisional.displayName,
                        Self.canonicalName(of: provisional.path),
                        provisionalColumns.captureDate,
                        provisionalColumns.width,
                        provisionalColumns.height,
                        provisionalColumns.orientation,
                        provisionalColumns.durationMilliseconds,
                        provisionalColumns.codec,
                        provisional.fileSize,
                        provisional.modifiedAt,
                        Self.quickHash(of: provisional.contentFingerprint),
                        provisional.otherName,
                        old.id,
                    ]
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
