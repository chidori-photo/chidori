import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Whole-library queries for move matching (#109, #128).
extension CatalogDatabase {
    public func mediaItems(fileSize: Int64, afterID: Int64, limit: Int) throws -> [MediaItem] {
        try readMatchingItems(
            """
            SELECT \(Self.mediaItemColumns)
            FROM media_items INDEXED BY idx_media_items_file_size
            WHERE file_size = ? AND id > ?
            ORDER BY id LIMIT ?
            """,
            [fileSize, afterID, limit]
        )
    }

    /// The index has no fingerprints, so SQLite goes through all items of this size. But it
    /// leaves out the others before the app gets them, which is what takes time.
    public func presentItems(
        fileSize: Int64, fingerprints: [ContentFingerprint], afterID: Int64, limit: Int
    ) throws -> [MediaItem] {
        let hashes = fingerprints.filter { $0.fileSize == fileSize }.compactMap(Self.quickHash)
        let marks = Array(repeating: "?", count: hashes.count).joined(separator: ", ")
        return try readMatchingItems(
            """
            SELECT \(Self.mediaItemColumns)
            FROM media_items INDEXED BY idx_media_items_file_size
            WHERE file_size = ? AND id > ? AND is_missing = 0 AND quick_hash IN (\(marks))
            ORDER BY id LIMIT ?
            """,
            [fileSize, afterID] + StatementArguments(hashes) + [limit]
        )
    }

    /// The rows of `idx_media_items_to_match`. SQLite uses a partial index only if the
    /// query repeats its condition. `INDEXED BY` makes a query fail instead of reading
    /// millions of rows if it doesn't.
    private static let itemsToMatch = """
        FROM media_items INDEXED BY idx_media_items_to_match
        WHERE is_provisional = 1 AND is_missing = 0 AND quick_hash IS NOT NULL
        """

    /// A single step in the index, however many items have the same size.
    private static let nextSizeToMatchSQL =
        "SELECT file_size \(itemsToMatch) AND file_size > ? ORDER BY file_size LIMIT 1"

    public func nextFileSizeToMatch(after fileSize: Int64) throws -> Int64? {
        try readForMatching { db in
            try Int64.fetchOne(db.cachedStatement(sql: Self.nextSizeToMatchSQL), arguments: [fileSize])
        }
    }

    public func nextFileSizesToMatch(
        after fileSize: Int64, through end: Int64, limit: Int, itemLimit: Int
    ) throws -> [SizeToMatch] {
        try readForMatching { db in
            let next = try db.cachedStatement(sql: Self.nextSizeToMatchSQL)
            let hasToWait = try db.cachedStatement(sql: Self.hasToWaitSQL)
            var found: [SizeToMatch] = []
            var itemCount = 0
            while found.count < limit, itemCount < itemLimit, found.last?.hasToWait != false,
                  let size = try Int64.fetchOne(next, arguments: [found.last?.fileSize ?? fileSize]), size <= end,
                  let row = try Row.fetchOne(hasToWait, arguments: [size, SizeToMatch.mostItems]) {
                found.append(SizeToMatch(fileSize: size, hasToWait: row["has_to_wait"]))
                itemCount += row["item_count"]
            }
            return found
        }
    }

    /// `SizeToMatch.hasToWait` for the size `?1`, and how many items it read for that: one more than the `?2`
    /// that a size may have at most, and each only once (`MATERIALIZED`). `can_be_matched` is
    /// `MediaItem.canBeMatched`.
    ///
    /// Items with the same fingerprint follow each other in the last part. Two of them are enough if one
    /// is provisional and one can be matched: if that is the same one, so can the other, unless it is
    /// provisional too.
    static let hasToWaitSQL = """
        WITH item AS MATERIALIZED (
            SELECT folder_id, is_missing, is_provisional, quick_hash,
                quick_hash IS NOT NULL AND (is_provisional = 0 OR \(isAnnotatedSQL)) AS can_be_matched
            FROM media_items INDEXED BY idx_media_items_file_size
            WHERE file_size = ?1 LIMIT ?2 + 1
        )
        SELECT (SELECT count(*) FROM item) AS item_count, (SELECT count(*) FROM item) <= ?2
            AND EXISTS (
                SELECT 1 FROM item CROSS JOIN folders ON folders.id = item.folder_id
                WHERE item.is_missing = 0 AND item.is_provisional = 1 AND item.quick_hash IS NULL
                    AND (folders.failure IS NULL OR folders.last_checked_at IS NOT NULL)
            )
            AND NOT EXISTS (
                SELECT 1 FROM item WHERE is_missing = 0 AND quick_hash IS NOT NULL
                GROUP BY quick_hash
                HAVING count(*) > 1 AND max(is_provisional) = 1 AND max(can_be_matched) = 1
            ) AS has_to_wait
        """

    public func itemsToMatch(fileSize: Int64, after last: MediaItem?, limit: Int) throws -> [MediaItem] {
        // SQLite compares row values like `(quick_hash, id)` from left to right. One byte
        // comes before every fingerprint, because all of them are longer.
        let lastHash = Self.quickHash(of: last?.contentFingerprint) ?? Data([0])
        return try readMatchingItems(
            """
            SELECT \(Self.mediaItemColumns) \(Self.itemsToMatch)
                AND file_size = ? AND (quick_hash, id) > (?, ?)
            ORDER BY quick_hash, id LIMIT ?
            """,
            [fileSize, lastHash, last?.id ?? 0, limit]
        )
    }

    public func countsOfItemsToMatch(
        _ fingerprints: [ContentFingerprint]
    ) throws -> [ContentFingerprint: Int] {
        try readForMatching { db in
            let statement = try db.cachedStatement(
                sql: "SELECT count(*) \(Self.itemsToMatch) AND file_size = ? AND quick_hash = ?"
            )
            var counts: [ContentFingerprint: Int] = [:]
            for fingerprint in fingerprints where counts[fingerprint] == nil {
                let count = try Int.fetchOne(
                    statement, arguments: [fingerprint.fileSize, Self.quickHash(of: fingerprint)]
                ) ?? 0
                counts[fingerprint] = count > 0 ? count : nil
            }
            return counts
        }
    }

    public func countOfItemsToMatch(fileSize: Int64) throws -> Int {
        try readForMatching { db in
            try Int.fetchOne(
                db.cachedStatement(sql: "SELECT count(*) \(Self.itemsToMatch) AND file_size = ?"),
                arguments: [fileSize]
            ) ?? 0
        }
    }

    /// The condition does the comparing, so nothing is read before. A name is the same in any spelling
    /// (D4). Without a fingerprint, `quick_hash = NULL` is never true, and nothing was compared.
    public func markCompared(_ compared: [MediaItem]) throws {
        guard !compared.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                // SQLite reads the SQL only once for all of them.
                let update = try db.makeStatement(sql: """
                    UPDATE media_items SET is_provisional = 0
                    WHERE id = ? AND is_missing = 0 AND folder_id = ? AND canonical_name = ?
                        AND file_size = ? AND modified_at = ? AND quick_hash = ?
                    """)
                for item in compared {
                    try update.execute(arguments: [
                        item.id, item.folderID, item.path.canonicalName, item.fileSize, item.modifiedAt,
                        Self.quickHash(of: item.contentFingerprint),
                    ])
                }
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private func readMatchingItems(_ sql: String, _ arguments: StatementArguments) throws -> [MediaItem] {
        try readForMatching { db in
            var folders: [Int64: Folder] = [:]
            return try Row.fetchAll(db.cachedStatement(sql: sql), arguments: arguments)
                .map { try Self.decodeMediaItem($0, db, folders: &folders) }
        }
    }

    /// Matching runs these queries for each of thousands of sizes, so they keep their
    /// statements (`cachedStatement`) instead of letting SQLite plan them again each time.
    private func readForMatching<Value>(_ body: (Database) throws -> Value) throws -> Value {
        do {
            return try dbQueue.read(body)
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}
