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

    public func mediaItemSwaps() -> MediaItemSwaps {
        swaps.withLock { $0 }
    }

    /// Swaps a labeled present item with a provisional item. The labeled item
    /// follows the old photo to the provisional item's path. The provisional
    /// item takes over the replacement at the labeled item's old path and
    /// stays provisional. IDs and dates added stay with their rows.
    public func swapReplacedMediaItems(oldItemID: Int64, provisionalItemID: Int64) throws -> Bool {
        do {
            return try dbQueue.write { db in
                let old = try Self.fetchMediaItem(db, id: oldItemID)
                let provisional = try Self.fetchMediaItem(db, id: provisionalItemID)
                guard provisional.isProvisional, !provisional.isMissing else {
                    throw CatalogError.invalidMediaItem
                }
                guard old.canSwapPlaces(with: provisional) else {
                    return false
                }
                self.swaps.withLock {
                    $0.begin(oldItemID: old.id, provisionalItemID: provisional.id)
                }
                // Runs before the next write starts, so swaps end in their order.
                db.afterNextTransaction(
                    onCommit: { _ in self.swaps.withLock { $0.end(isSaved: true) } },
                    onRollback: { _ in self.swaps.withLock { $0.end(isSaved: false) } }
                )
                // Free the old path first: a name is unique among present items.
                try db.execute(
                    sql: "UPDATE media_items SET is_missing = 1 WHERE id = ?",
                    arguments: [old.id]
                )
                try Self.saveFile(
                    of: old,
                    to: provisional.id,
                    label: provisional.labelAfterSwap,
                    replacedPhoto: provisional.replacedPhoto,
                    isProvisional: true,
                    db
                )
                try Self.saveFile(
                    of: provisional,
                    to: old.id,
                    label: old.colorLabel,
                    replacedPhoto: nil,
                    isProvisional: false,
                    db
                )
                return true
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
