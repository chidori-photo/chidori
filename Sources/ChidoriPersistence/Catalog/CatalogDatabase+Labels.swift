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
    public func setMediaItemColorLabels(
        _ shown: [MediaItem], label: Label?
    ) throws -> (items: [MediaItem], change: ColorLabelChange) {
        guard !shown.isEmpty else {
            return ([], ColorLabelChange(photos: []))
        }
        do {
            return try dbQueue.write { db in
                let items = try Self.fetchItemsStillInPlace(db, shown)
                let changed = items.filter { $0.colorLabel != label }
                for item in changed {
                    try db.execute(
                        sql: "UPDATE media_items SET color_label = ? WHERE id = ?",
                        arguments: [label?.rawValue, item.id]
                    )
                }
                let unreadChange = try label.map { label in
                    try noteGiven(db, to: changed) { $1.give(label, replacing: $0.colorLabel) }
                }
                let photos = changed.map {
                    ColorLabelChange.Photo(
                        itemID: $0.id, fileSize: $0.fileSize, modifiedAt: $0.modifiedAt,
                        before: $0.colorLabel, after: label
                    )
                }
                let itemsNow = items.map { item in
                    let labeled = item.withColorLabel(label)
                    return unreadChange == nil || item.isMissing || item.colorLabel == label
                        ? labeled : labeled.withUnreadChange(unreadChange)
                }
                return (itemsNow, ColorLabelChange(photos: photos, matchCount: matchCount))
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
