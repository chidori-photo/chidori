import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Giving a folder the name that it got outside chidori.
extension CatalogDatabase {
    public func renameFolder(
        _ folderID: Int64, from old: RelativePath, to new: RelativePath,
        compared: [Int64: ComparedPhoto], absent: Set<Int64>
    ) throws -> FolderRename {
        // Before the transaction, because a label waits for that.
        let hashes = compared.compactMapValues { Self.quickHash(of: $0.fingerprint) }
        return try writeCatalog { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT \(Self.folderColumns) FROM folders WHERE id = ?", arguments: [folderID]
            ) else {
                return .refused
            }
            var folder = try Self.decodeFolder(row)
            guard !folder.isMissing, folder.path.hasSameDisplaySpelling(as: old) else {
                return .refused
            }
            try folder.takeNewName(new)
            try Self.requireParent(db, id: folder.parentID, of: new, volumeID: folder.volumeID)
            guard try !Self.isTaken(db, new, onVolume: folder.volumeID) else {
                return .refused
            }

            let folderIDs = try Self.folderIDs(db, from: folderID, at: old)
            var unproven: [Int64] = []
            var unprovable: [Int64] = []
            // Reuses one row, which a list of all rows would copy.
            let items = try Row.fetchCursor(db, sql: Self.annotatedItemsBelowSQL, arguments: [folderID])
            while let item = try items.next() {
                let id: Int64 = item[0]
                let isMissing: Bool = item[1]
                // It stays missing, because there is no file to take for it. Not every missing one is among
                // these: one can go missing after the folders were compared, and get its first label then.
                if isMissing && absent.contains(id) { continue }
                guard let hash = item[4] as Data? else {
                    unprovable.append(id)
                    continue
                }
                guard let photo = compared[id], photo.fingerprint.fileSize == item[2],
                      KnownFile.isSameTime(photo.modifiedAt, item[3]), hashes[id] == hash else {
                    unproven.append(id)
                    continue
                }
            }
            guard unprovable.isEmpty else {
                return .unprovable(itemIDs: unprovable.sorted())
            }
            guard unproven.isEmpty else {
                return .unproven(itemIDs: unproven.sorted())
            }

            try db.execute(sql: Self.renameBelowSQL, arguments: [
                folderID, new.displayPath, old.displayPath, new.canonicalKey, old.canonicalKey,
            ])
            try Self.saveFolderNames(db, folder, isRespelled: false)
            return .renamed(folderIDs: folderIDs, newestCollectionID: try Self.newestCollectionID(db))
        }
    }

    /// SQLite keeps the highest ID of a table with `AUTOINCREMENT` in a table of its own, so that it never gives
    /// one twice. It has no row before the first ID.
    private static func newestCollectionID(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT seq FROM sqlite_sequence WHERE name = 'smart_collections'") ?? 0
    }

    /// Whether the catalog has a folder with this path, missing or not.
    private static func isTaken(_ db: Database, _ path: RelativePath, onVolume volumeID: Int64) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM folders WHERE volume_id = ? AND canonical_key = ?)",
            arguments: [volumeID, path.canonicalKey]
        ) ?? false
    }

    /// A folder and all folders inside it. It finds them by their parents, because the start of the path
    /// could also match other folders. `UNION` leaves out what was found before, so it ends even if damaged
    /// folders contain each other.
    private static let belowSQL = """
        WITH RECURSIVE below(id) AS (
            SELECT ?1 UNION SELECT folders.id FROM folders JOIN below ON folders.parent_id = below.id
        )
        """

    /// Whether the paths really begin with that of the folder, which the change builds on. With a NUL in one,
    /// `substr` would leave out what comes after it. `decodeFolder` has looked at the folder's own path.
    private static let foldersBelowSQL = """
        \(belowSQL)
        SELECT id, id = ?1
            OR (substr(display_path, 1, length(?2) + 1) = ?2 || '/'
                AND substr(canonical_key, 1, length(?3) + 1) = ?3 || '/'
                AND instr(display_path, char(0)) = 0
                AND instr(canonical_key, char(0)) = 0)
        FROM folders WHERE id IN (SELECT id FROM below)
        """

    private static func folderIDs(_ db: Database, from folderID: Int64, at path: RelativePath) throws -> Set<Int64> {
        var ids: Set<Int64> = []
        let rows = try Row.fetchCursor(
            db, sql: foldersBelowSQL, arguments: [folderID, path.displayPath, path.canonicalKey])
        while let row = try rows.next() {
            guard row[1] else { throw CatalogError.invalidStoredData }
            ids.insert(row[0])
        }
        return ids
    }

    /// As in `labeledPhotosSQL`, `CASE` keeps SQLite from reading the rows of the others.
    private static let annotatedItemsBelowSQL = """
        \(belowSQL)
        SELECT id, is_missing, file_size, modified_at, quick_hash
        FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT id FROM below) AND CASE WHEN \(isAnnotatedSQL) THEN 1 END
        """

    /// Puts ?2 and ?4, the new path and its key, in front of what comes after the old ones. Without a time,
    /// the next check lists each of the folders.
    private static let renameBelowSQL = """
        \(belowSQL)
        UPDATE folders SET
            display_path = ?2 || substr(display_path, length(?3) + 1),
            canonical_key = ?4 || substr(canonical_key, length(?5) + 1),
            listed_modified_at = NULL
        WHERE id IN (SELECT id FROM below)
        """
}
