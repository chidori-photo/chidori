import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder and media item color-label writes for `CatalogDatabase`.
extension CatalogDatabase {
    /// Sets or clears a folder's color label, returning the updated folder.
    public func setFolderColorLabel(folderID: Int64, label: Label?) throws -> Folder {
        do {
            return try dbQueue.write { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    throw CatalogError.folderNotFound(folderID)
                }
                var folder = try Self.decodeFolder(row)
                folder.setColorLabel(label)
                try db.execute(
                    sql: "UPDATE folders SET color_label = ? WHERE id = ?",
                    arguments: [label?.rawValue, folder.id]
                )
                return folder
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Sets or clears a batch of media items' color labels in one transaction.
    ///
    /// Every ID must resolve before any change is kept; an unknown ID throws
    /// `CatalogError.mediaItemNotFound` and rolls back the whole batch.
    public func setMediaItemColorLabels(ids: [Int64], label: Label?) throws -> [MediaItem] {
        let uniqueIDs = Array(Set(ids)).sorted()
        guard !uniqueIDs.isEmpty else {
            return []
        }
        do {
            return try dbQueue.write { db in
                var updated: [MediaItem] = []
                updated.reserveCapacity(uniqueIDs.count)
                for id in uniqueIDs {
                    guard let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT id, volume_id, folder_id, kind, display_name, display_path,
                                   canonical_key, random_key, capture_date, width, height,
                                   orientation, duration_ms, codec, file_size, modified_at,
                                   date_added, quick_hash, is_missing, is_provisional,
                                   color_label
                            FROM media_items WHERE id = ? LIMIT 1
                            """,
                        arguments: [id]
                    ) else {
                        throw CatalogError.mediaItemNotFound(id)
                    }
                    updated.append(try Self.decodeMediaItem(row).withColorLabel(label))
                }
                for item in updated {
                    try db.execute(
                        sql: "UPDATE media_items SET color_label = ? WHERE id = ?",
                        arguments: [label?.rawValue, item.id]
                    )
                }
                return updated
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
