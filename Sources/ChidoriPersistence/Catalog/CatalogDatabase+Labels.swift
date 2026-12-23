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
                        SELECT \(Self.folderColumns)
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
    /// Every item must exist, with the path and file it was shown with, before any
    /// change is kept. Otherwise `CatalogError.mediaItemNotFound` or
    /// `.mediaItemMoved` rolls back the whole batch.
    public func setMediaItemColorLabels(_ shown: [MediaItem], label: Label?) throws -> [MediaItem] {
        guard !shown.isEmpty else {
            return []
        }
        do {
            return try dbQueue.write { db in
                let updated = try shown.map { shown in
                    let item = try Self.fetchMediaItem(db, id: shown.id)
                    guard item.isStillInPlace(shown) else {
                        throw CatalogError.mediaItemMoved(shown.id)
                    }
                    return item.withColorLabel(label)
                }
                for item in updated {
                    try db.execute(
                        sql: """
                            UPDATE media_items
                            SET color_label = ?, replaced_size = NULL, replaced_hash = NULL,
                                replaced_modified_at = NULL, replaced_capture_date = NULL
                            WHERE id = ?
                            """,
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
