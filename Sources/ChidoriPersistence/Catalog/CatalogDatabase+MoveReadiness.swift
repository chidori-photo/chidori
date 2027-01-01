import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Finds the photos that decide whether a folder can be moved outside chidori. `MoveReadinessCount`
/// has the rules.
extension CatalogDatabase: MoveReadinessCatalog {
    public func moveReadiness(
        ofFolder folderID: Int64, at now: Int64, failures: ReadFailures
    ) async throws -> MoveReadiness {
        // Before the read as well. If a photo is read while this counts, the read below doesn't see its
        // new fingerprint, but by then its read is no longer due.
        let dueBefore = dueReads.withLock { $0.itemIDs }
        // One read, so that nothing changes in between. Others can read and write meanwhile. As for a
        // filter, the asynchronous `read` interrupts SQLite when the task is canceled.
        return try await readInterruptibly { [self] db in
            var count = MoveReadinessCount(
                of: folderID, among: try Self.folderFacts(db), waiting: try Self.foldersLeftToJob(db),
                at: now, failures: failures)
            guard !count.folderIDs.isEmpty else { return count.result }
            let folderIDs = count.folderIDs.sorted()
            count.addFilesInTwoSpellings(try Int.fetchOne(
                db, sql: Self.filesInTwoSpellingsSQL, arguments: [Self.json(folderIDs)]) ?? 0)
            if !count.foldersToFindContentIn.isEmpty {
                count.addFoldersWithContent(try Int64.fetchAll(
                    db, sql: Self.foldersWithContentSQL, arguments: [Self.json(count.foldersToFindContentIn)]))
            }
            try Self.addCollections(db, movingFolder: folderID, to: &count)
            // Those that the user has just labeled, which the read can see already.
            let due = Set(dueBefore).union(dueReads.withLock { $0.itemIDs })
            let sizes = try Self.addPhotosAlone(db, in: folderIDs, due: due, to: &count)
            try Self.addPhotos(db, ofSizes: sizes, due: Array(due), to: &count)
            return count.result
        }
    }

    private static func folderFacts(_ db: Database) throws -> [MoveReadinessCount.FolderFacts] {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT id, parent_id, index_state, last_checked_at, failure IS NOT NULL, is_missing, subfolders_known,
                other_name IS NOT NULL, color_label IS NOT NULL, is_chosen,
                CASE WHEN listed_modified_at IS NOT NULL THEN
                    (SELECT last_rescan_at FROM volumes WHERE volumes.id = folders.volume_id) END
            FROM folders ORDER BY id
            """)
        var folders: [MoveReadinessCount.FolderFacts] = []
        while let row = try rows.next() {
            guard let state = IndexState(rawValue: row[2]) else { throw CatalogError.invalidStoredData }
            folders.append(MoveReadinessCount.FolderFacts(
                id: row[0], parentID: row[1], indexState: state, lastCheckedAt: row[3], unchangedAt: row[10], hasFailed: row[4],
                isMissing: row[5], isChosen: row[9], subfoldersKnown: row[6], hasOtherName: row[7], hasLabel: row[8]))
        }
        return folders
    }

    /// The same folders as `CatalogStore.foldersWaitingForActiveJob`, but as of this read.
    private static func foldersLeftToJob(_ db: Database) throws -> Set<Int64> {
        guard let job = try fetchActiveIndexJob(db) else { return [] }
        return try job.folderIDsToResume(in: fetchFolders(db))
    }

    /// Adds the smart collections that a move concerns. One whose rules can't be read is left out here,
    /// because opening it says so.
    private static func addCollections(
        _ db: Database, movingFolder folderID: Int64, to count: inout MoveReadinessCount
    ) throws {
        let path = try String.fetchOne(db, sql: """
            SELECT substr(folders.canonical_key, length(root.canonical_key) + 1)
            FROM folders CROSS JOIN folders AS root ON root.parent_id IS NULL
            WHERE folders.id = ?
            """, arguments: [folderID]) ?? ""
        let ids = try Int64.fetchAll(db, sql: "SELECT id FROM smart_collections ORDER BY canonical_name, id")
        for id in ids {
            do {
                count.add(try fetchSmartCollection(db, id: id), movingFolderAt: path)
            } catch is CatalogError {}
        }
    }

    static let filesInTwoSpellingsSQL = """
        SELECT count(*) FROM media_items INDEXED BY idx_media_items_other_name
        WHERE other_name IS NOT NULL AND is_missing = 0 AND folder_id IN (SELECT value FROM json_each(?))
        """

    /// Ends with the first such file in each folder, which nearly always is the first one at all.
    static let foldersWithContentSQL = """
        SELECT value FROM json_each(?) WHERE EXISTS (
            SELECT 1 FROM media_items INDEXED BY idx_media_items_shuffle
            WHERE folder_id = value AND is_missing = 0 AND file_size > 0
        )
        """

    /// The labeled photos in some folders, and whether another photo has the same size.
    ///
    /// As in `annotatedItemsWithoutFingerprintSQL`, `CASE` keeps SQLite from reading the rows of the
    /// others. Whether a size is there twice, it finds out from the index alone.
    static let labeledPhotosSQL = """
        SELECT id, folder_id, file_size, modified_at, quick_hash, is_provisional,
            EXISTS (
                SELECT 1 FROM media_items AS other INDEXED BY idx_media_items_file_size
                WHERE other.file_size = media_items.file_size AND other.id <> media_items.id
            )
        FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0
            AND CASE WHEN \(isAnnotatedSQL) THEN 1 END
        """

    /// Adds the labeled photos whose size no other photo has, which are most of them. Returns the
    /// sizes of the others.
    private static func addPhotosAlone(
        _ db: Database, in folderIDs: [Int64], due: Set<Int64>, to count: inout MoveReadinessCount
    ) throws -> [Int64] {
        var sizes: Set<Int64> = []
        for start in stride(from: 0, to: folderIDs.count, by: 500) {
            let some = Array(folderIDs[start..<min(start + 500, folderIDs.count)])
            // Reuses one row, which a list of all rows would copy.
            let rows = try Row.fetchCursor(
                db.cachedStatement(sql: labeledPhotosSQL), arguments: [json(some)])
            while let row = try rows.next() {
                let size: Int64 = row[2]
                if row[6] {
                    sizes.insert(size)
                    continue
                }
                let id: Int64 = row[0]
                count.add(alone: MoveReadinessCount.Photo<Data>(
                    id: id, folderID: row[1], fileSize: size, modifiedAt: row[3],
                    fingerprint: due.contains(id) ? nil : row[4],
                    isMissing: false, isProvisional: row[5], isAnnotated: true))
            }
        }
        return sizes.sorted()
    }

    /// All photos of some sizes, wherever they are, in the order that `MoveReadinessCount` needs. SQLite
    /// sorts them, so that not even a size that hundreds of thousands have takes much memory here.
    ///
    /// A present one whose file has to be read once more counts as unread (`DueReads`). A missing one
    /// has no file anymore, and stands for the photo that it had.
    static let photosOfSizesSQL = """
        SELECT id, folder_id, file_size, modified_at,
            CASE WHEN is_missing OR id NOT IN (SELECT value FROM json_each(?2)) THEN quick_hash END AS known_hash,
            is_missing, is_provisional, \(isAnnotatedSQL)
        FROM media_items INDEXED BY idx_media_items_file_size
        WHERE file_size IN (SELECT value FROM json_each(?1))
        ORDER BY file_size, known_hash
        """

    private static func addPhotos(
        _ db: Database, ofSizes sizes: [Int64], due: [Int64], to count: inout MoveReadinessCount
    ) throws {
        let due = try json(due)
        for start in stride(from: 0, to: sizes.count, by: 5_000) {
            let some = Array(sizes[start..<min(start + 5_000, sizes.count)])
            let rows = try Row.fetchCursor(
                db.cachedStatement(sql: photosOfSizesSQL), arguments: [json(some), due])
            var group = MoveReadinessCount.SameSize<Data>()
            while let row = try rows.next() {
                count.add(MoveReadinessCount.Photo<Data>(
                    id: row[0], folderID: row[1], fileSize: row[2], modifiedAt: row[3], fingerprint: row[4],
                    isMissing: row[5], isProvisional: row[6], isAnnotated: row[7]), to: &group)
            }
            count.end(&group)
        }
    }
}
