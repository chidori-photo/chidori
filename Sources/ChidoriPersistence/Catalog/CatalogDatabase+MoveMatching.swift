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
    public func nextFileSizeToMatch(after fileSize: Int64) throws -> Int64? {
        try readForMatching { db in
            try Int64.fetchOne(
                db.cachedStatement(
                    sql: "SELECT file_size \(Self.itemsToMatch) AND file_size > ? ORDER BY file_size LIMIT 1"
                ),
                arguments: [fileSize]
            )
        }
    }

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
