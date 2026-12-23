import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Whole-library queries for move matching (#109, #128).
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

    /// Starts from the few folders checked in that time, and stops at the first such
    /// item of each. So items that can never be hashed cost nothing.
    public func folderIDsWithUnhashedItems(
        checkedAfter start: Int64,
        upTo end: Int64
    ) throws -> Set<Int64> {
        do {
            return try dbQueue.read { db in
                try Int64.fetchSet(db, sql: Self.unhashedItemsSQL, arguments: [start, end])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// `INDEXED BY` keeps SQLite from reading all provisional items for each folder.
    static let unhashedItemsSQL = """
        SELECT id FROM folders
        WHERE last_checked_at > ? AND last_checked_at <= ?
            AND index_state IN ('indexed', 'stale') AND failure IS NULL AND is_missing = 0
            AND EXISTS (
                SELECT 1 FROM media_items INDEXED BY idx_media_items_present_name
                WHERE folder_id = folders.id AND is_missing = 0
                    AND is_provisional = 1 AND quick_hash IS NULL
            )
        """
}
