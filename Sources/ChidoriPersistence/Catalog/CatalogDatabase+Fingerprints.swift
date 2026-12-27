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

    /// The index holds the label and the ID, and the keywords are looked up by ID. `CASE`
    /// keeps the order: SQLite reads the row of an item, which has the fingerprint, only
    /// if it has a label or keywords. With `AND`, it would read all rows first.
    static let annotatedItemsWithoutFingerprintSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0
            AND CASE WHEN \(isAnnotatedSQL) THEN quick_hash IS NULL END
        """

    public func itemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        try numbers(Self.itemsWithoutFingerprintInFoldersSQL, folderIDs)
    }

    /// `INDEXED BY` keeps SQLite from starting with the sizes or fingerprints of all photos.
    static let itemsWithoutFingerprintInFoldersSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_present_name
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0 AND quick_hash IS NULL
        """

    public func itemIDsWithoutFingerprint(fileSizes: [Int64]) throws -> [Int64] {
        try numbers(Self.itemsWithoutFingerprintOfSizesSQL, fileSizes)
    }

    static let itemsWithoutFingerprintOfSizesSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_file_size
        WHERE file_size IN (SELECT value FROM json_each(?)) AND is_missing = 0 AND quick_hash IS NULL
        """

    public func fileSizes(
        among sizes: [Int64], ofAtMost limit: Int, withoutFingerprintInFolders folderIDs: [Int64]
    ) throws -> Set<Int64> {
        do {
            let arguments: StatementArguments = try [Self.json(sizes), Self.json(folderIDs), limit + 1, limit]
            return try dbQueue.read {
                try Int64.fetchSet($0, sql: Self.sizesOfFewItemsWithoutFingerprintSQL, arguments: arguments)
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Stops counting the photos of a size at the first one too many, because hundreds of thousands
    /// can have it. SQLite reads the list of folders only once for all sizes.
    static let sizesOfFewItemsWithoutFingerprintSQL = """
        SELECT size.value FROM json_each(?) AS size
        WHERE (SELECT count(*) FROM (
            SELECT 1 FROM media_items INDEXED BY idx_media_items_file_size
            WHERE file_size = size.value AND is_missing = 0 AND quick_hash IS NULL
                AND folder_id IN (SELECT value FROM json_each(?))
            LIMIT ?
        )) <= ?
        """

    public func itemsOfSharedSizes(after last: SizePosition?, limit: Int) throws -> SharedSizesStep {
        let start = last ?? .beforeAll
        let arguments: StatementArguments = [start.fileSize, start.itemID, limit]
        do {
            return try dbQueue.read { db in
                let end = try Row.fetchOne(
                    db.cachedStatement(sql: "SELECT file_size, id FROM (\(Self.nextSizesSQL)) LIMIT 1 OFFSET ?3 - 1"),
                    arguments: arguments
                )
                let rows = try Row.fetchAll(
                    db.cachedStatement(sql: Self.itemsOfSharedSizesSQL), arguments: arguments
                )
                return SharedSizesStep(
                    items: rows.map { row in
                        ItemOfSharedSize(
                            id: row[0], shape: FileShape(fileSize: row[1], width: row[2], height: row[3]),
                            hasFingerprint: row[4]
                        )
                    },
                    last: end.map { SizePosition(fileSize: $0[0], itemID: $0[1]) }
                )
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// The next `?3` items after the size `?1` and the ID `?2`, from the index alone.
    ///
    /// The rest of that size and the larger ones are two queries, which SQLite merges in order until
    /// it reaches the limit. `(file_size, id) > (?1, ?2)` is shorter, but whether that finds the
    /// start in the index depends on the version. The 3.54 of macOS does, but a 3.55 used only
    /// the size, and went through all earlier items of that size in each step.
    private static let nextSizesSQL = """
        SELECT file_size, id FROM media_items INDEXED BY idx_media_items_file_size
        WHERE file_size = ?1 AND id > ?2
        UNION ALL
        SELECT file_size, id FROM media_items INDEXED BY idx_media_items_file_size
        WHERE file_size > ?1
        ORDER BY file_size, id LIMIT ?3
        """

    /// `CROSS JOIN` keeps the order, so that SQLite reads the row of an item only if another one
    /// has its size.
    static let itemsOfSharedSizesSQL = """
        WITH step AS MATERIALIZED (\(nextSizesSQL))
        SELECT step.id, step.file_size, item.width, item.height, item.quick_hash IS NOT NULL
        FROM step CROSS JOIN media_items AS item ON item.id = step.id
        WHERE item.is_missing = 0 AND EXISTS (
            SELECT 1 FROM media_items AS other INDEXED BY idx_media_items_file_size
            WHERE other.file_size = step.file_size AND other.id <> step.id
        )
        ORDER BY step.file_size, step.id
        """

    public func missingFileSizesToMatch(inFolders folderIDs: [Int64]) throws -> Set<Int64> {
        Set(try numbers(Self.missingSizesToMatchSQL, folderIDs))
    }

    /// Few photos are missing, so few rows are read.
    static let missingSizesToMatchSQL = """
        SELECT DISTINCT file_size FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 1
            AND quick_hash IS NOT NULL AND (is_provisional = 0 OR \(isAnnotatedSQL))
        """

    /// Runs a query whose only argument is a list of numbers, and which returns numbers.
    private func numbers(_ sql: String, _ list: [Int64]) throws -> [Int64] {
        do {
            let list = try Self.json(list)
            return try dbQueue.read { try Int64.fetchAll($0, sql: sql, arguments: [list]) }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    public func annotatedItemIDsWithFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        do {
            let folders = try Self.json(folderIDs)
            return try dbQueue.read { db in
                try Int64.fetchAll(db, sql: Self.annotatedItemsWithFingerprintSQL, arguments: [folders])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Like `annotatedItemsWithoutFingerprintSQL`.
    static let annotatedItemsWithFingerprintSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0
            AND CASE WHEN \(isAnnotatedSQL) THEN quick_hash IS NOT NULL END
        """

    public func itemIDsWithTwins(among itemIDs: [Int64], includingCopies: Bool) throws -> Set<Int64> {
        do {
            let items = try Self.json(itemIDs)
            return try dbQueue.read { db in
                try Int64.fetchSet(db, sql: Self.itemsWithTwinsSQL, arguments: [items, includingCopies])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    public func missingItemIDsToFollow(inFolders folderIDs: [Int64]) throws -> [Int64] {
        do {
            let folders = try Self.json(folderIDs)
            return try dbQueue.read { try Int64.fetchAll($0, sql: Self.missingItemsToFollowSQL, arguments: [folders]) }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Like `annotatedItemsWithoutFingerprintSQL`. Those that were missing during a whole rescan were
    /// followed by it, and so were those without a time, from before it was saved.
    static let missingItemsToFollowSQL = """
        SELECT id FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 1
            AND CASE WHEN \(isAnnotatedSQL) THEN quick_hash IS NOT NULL
                AND missing_since > (SELECT ifnull(max(last_full_rescan_at), -1) FROM volumes)
            END
        """

    public func presentTwinIDs(ofMissingItems itemIDs: [Int64], limit: Int) throws -> [Int64] {
        do {
            let items = try Self.json(itemIDs)
            return try dbQueue.read { db in
                try Int64.fetchAll(db, sql: Self.presentTwinsSQL, arguments: [items, false, limit])
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    static let itemsWithTwinsSQL = twinsSQL("SELECT DISTINCT item.id")

    static let presentTwinsSQL = """
        \(twinsSQL("SELECT DISTINCT twin.id")) AND item.is_missing = 1 AND twin.is_missing = 0
        ORDER BY twin.id LIMIT ?
        """

    /// Pairs the given items with their twins (`KnownFile.isSameFile`).
    ///
    /// The index finds photos of the same size. Many can have one size, so SQLite goes
    /// through the photos of each size once, whatever the number of given items that have it,
    /// and looks for these among the few given. `CROSS JOIN` keeps that order, and
    /// `MATERIALIZED` reads the given items only once.
    private static func twinsSQL(_ select: String) -> String {
        """
        WITH item AS MATERIALIZED (
            SELECT id, is_missing, file_size, \(second("modified_at")) AS second, quick_hash
            FROM media_items WHERE id IN (SELECT value FROM json_each(?))
        )
        \(select)
        FROM media_items AS twin INDEXED BY idx_media_items_file_size CROSS JOIN item
        WHERE twin.file_size IN (SELECT file_size FROM item)
            AND item.file_size = twin.file_size AND item.second = \(second("twin.modified_at"))
            AND item.id <> twin.id
            AND (? OR item.quick_hash IS NULL OR item.quick_hash IS NOT twin.quick_hash)
        """
    }

    /// The whole second of a time in milliseconds, rounded down also before 1970, as in
    /// `KnownFile`. The division of SQLite rounds towards zero.
    private static func second(_ time: String) -> String {
        "((\(time) - ((\(time) % 1000) + 1000) % 1000) / 1000)"
    }

    /// The user gave these items something. `items` are as they were before. Call it at the end of
    /// the transaction, when nothing can refuse the change anymore.
    func noteGiven(to items: [MediaItem], label: Label? = nil, rating: Rating = .unrated) {
        dueReads.withLock { due in
            for item in items { due.give(item, label: label, rating: rating) }
        }
    }

    /// The same for the keywords that `photos` really got. One that an item had already is older,
    /// and stays with the photo that it was given to.
    func noteGiven(to items: [MediaItem], _ photos: [KeywordChange.Photo]) {
        let keywordIDs = Dictionary(uniqueKeysWithValues: photos.lazy.map { ($0.itemID, $0.keywordIDs) })
        dueReads.withLock { due in
            for item in items {
                if let new = keywordIDs[item.id] { due.give(item, keywordIDs: new) }
            }
        }
    }

    public func itemIDsWithDueRead(among itemIDs: [Int64]) throws -> Set<Int64> {
        do {
            return try dbQueue.read { try itemIDsWithDueRead($0, among: itemIDs) }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    func itemIDsWithDueRead(_ db: Database, among itemIDs: [Int64]) throws -> Set<Int64> {
        let due = dueReads.withLock { $0 }
        let ids = itemIDs.filter(due.isDue)
        guard !ids.isEmpty else { return [] }
        let keywordIDs = Dictionary(
            grouping: try Row.fetchAll(db, sql: """
                SELECT item_id, keyword_id FROM media_item_keywords WHERE item_id IN (SELECT value FROM json_each(?))
                """, arguments: [Self.json(ids)]),
            by: { $0[0] as Int64 }
        ).mapValues { Set($0.map { $0[1] as Int64 }) }
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, color_label, rating FROM media_items
            WHERE is_missing = 0 AND id IN (SELECT value FROM json_each(?))
            """, arguments: [Self.json(ids)])
        return Set(rows.compactMap { row in
            let id: Int64 = row[0]
            let label = (row[1] as String?).flatMap(Label.init(rawValue:))
            let rating = Rating(stored: row[2]) ?? .unrated
            return due.isDue(id, having: label, rating: rating, keywordIDs: keywordIDs[id] ?? []) ? id : nil
        })
    }

    public func endDueReads(of itemIDs: Set<Int64>) {
        dueReads.withLock { $0.end(itemIDs) }
    }

    /// An item takes the photo with this fingerprint, which the catalog may have in another place.
    /// Another photo is there by now, and as long as both places seem to have copies, nobody would
    /// notice if the two changed places again. So the other one has to be read as well.
    ///
    /// It keeps its fingerprint if it has a label or keywords, because these need it to follow
    /// their photo. As a new item, it is compared with the one here all the same.
    static func forgetOtherPlaces(_ db: Database, of draft: MediaItemDraft, exceptItem itemID: Int64) throws {
        try db.execute(
            sql: """
                UPDATE media_items INDEXED BY idx_media_items_file_size SET
                    is_provisional = 1,
                    quick_hash = iif(\(isAnnotatedSQL), quick_hash, NULL)
                WHERE file_size = ? AND quick_hash = ? AND is_missing = 0 AND id <> ?
                    AND \(second("modified_at")) = \(second("?"))
                """,
            arguments: [draft.fileSize, quickHash(of: draft.contentFingerprint), itemID]
                + StatementArguments(Array(repeating: draft.modifiedAt, count: 2))
        )
    }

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
