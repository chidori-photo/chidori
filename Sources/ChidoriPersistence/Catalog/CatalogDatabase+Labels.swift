import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder and media item color-label writes for `CatalogDatabase`.
extension CatalogDatabase {
    /// `CROSS JOIN` makes SQLite look up each item by its ID instead of going through all.
    public func colorLabels(ofItems itemIDs: Set<Int64>) throws -> Set<Label?> {
        do {
            let ids = try Self.json(Array(itemIDs))
            let stored = try dbQueue.read { db in
                try Set(String?.fetchAll(db, sql: """
                    SELECT DISTINCT items.color_label FROM json_each(?) AS selected
                    CROSS JOIN media_items AS items ON items.id = selected.value
                    """, arguments: [ids]))
            }
            return Set(try stored.map { name in
                try name.map { name in
                    guard let label = Label(rawValue: name) else { throw CatalogError.invalidStoredData }
                    return label
                }
            })
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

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
                // Also if it had that label. One too many does no harm.
                noteWork(db)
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
                if let label { noteGiven(to: changed, label: label) }
                let photos = changed.map {
                    ColorLabelChange.Photo(
                        itemID: $0.id, fileSize: $0.fileSize, modifiedAt: $0.modifiedAt,
                        before: $0.colorLabel, after: label
                    )
                }
                noteWork(db, photos.count)
                return (items.map { $0.withColorLabel(label) }, ColorLabelChange(photos: photos, matchCount: matchCount))
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
