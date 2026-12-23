import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Fingerprints of single items for `CatalogDatabase`.
extension CatalogDatabase {
    public func annotatedItemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        do {
            let folders = try Self.json(folderIDs)
            return try dbQueue.read { db in
                try Int64.fetchAll(db, sql: Self.annotatedItemsWithoutFingerprintSQL, arguments: [folders])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// The index holds the label, so SQLite reads the row of a labeled item only.
    static let annotatedItemsWithoutFingerprintSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0
            AND color_label IS NOT NULL AND quick_hash IS NULL
        """

    public func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool {
        do {
            return try dbQueue.write { db in
                // Matching may have removed it.
                let id = try Int64.fetchOne(db, sql: "SELECT id FROM media_items WHERE id = ?", arguments: [item.id])
                guard let now = try id.map({ try Self.fetchMediaItem(db, id: $0) }),
                      now.isStillInPlace(item), now.contentFingerprint == nil else {
                    return false
                }
                guard fingerprint.fileSize == now.fileSize else {
                    throw CatalogError.invalidMediaItem
                }
                try db.execute(
                    sql: "UPDATE media_items SET quick_hash = ? WHERE id = ?",
                    arguments: [Self.quickHash(of: fingerprint), now.id]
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
