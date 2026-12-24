import GRDB
import ChidoriDomain
import ChidoriServices

/// Renaming, moving and deleting keywords (decision 0021, sections 5 and 6).
extension CatalogDatabase {
    public func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        do {
            return try dbQueue.read { db in
                _ = try Self.fetchKeyword(db, id: keywordID)
                let row = try Row.fetchOne(db, sql: """
                    \(Self.branchSQL)
                    SELECT (SELECT COUNT(*) FROM branch), COUNT(DISTINCT links.item_id)
                    FROM branch CROSS JOIN media_item_keywords AS links ON links.keyword_id = branch.id
                    """, arguments: [keywordID])
                return KeywordDeletionSize(keywordCount: row?[0] ?? 0, photoCount: row?[1] ?? 0)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    public func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename {
        try writeKeywords { db in
            let keyword = try Self.fetchKeyword(db, id: keywordID)
            if let other = try Self.rename(db, keyword, to: name) {
                throw CatalogError.keywordNameTaken(by: other)
            }
            return KeywordRename(keywordID: keywordID, before: keyword.name, after: name)
        }
    }

    public func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        try writeKeywords { db in
            _ = try Self.fetchKeyword(db, id: keywordID)
            // `branch` lists each keyword after its parent, and reading them by their
            // place in it keeps that order.
            let ids = try Int64.fetchAll(
                db, sql: "\(Self.branchSQL) SELECT id FROM branch ORDER BY depth, id", arguments: [keywordID]
            )
            let keywords = try ids.map { try Self.fetchKeyword(db, id: $0) }
            let photos = try Self.fetchPhotos(db, inBranch: keywordID)
            try db.execute(
                sql: "\(Self.branchSQL) DELETE FROM media_item_keywords WHERE keyword_id IN (SELECT id FROM branch)",
                arguments: [keywordID]
            )
            // SQLite refuses to delete a keyword that has others inside it.
            for id in ids.reversed() {
                try db.execute(sql: "DELETE FROM keywords WHERE id = ?", arguments: [id])
            }
            return KeywordChange(.removed, photos: photos, deletedKeywords: keywords, matchCount: matchCount)
        }
    }

    /// Changes the name, or returns the ID of the other keyword in the same place that
    /// already has it.
    static func rename(_ db: Database, _ keyword: Keyword, to name: KeywordName) throws -> Int64? {
        if let other = try keywordID(db, named: name, inside: keyword.parentID), other != keyword.id {
            return other
        }
        try db.execute(
            sql: "UPDATE keywords SET name = ?, canonical_name = ? WHERE id = ?",
            arguments: [name.text, name.canonicalText, keyword.id]
        )
        return nil
    }

    /// Puts a keyword into another one, or at the top. Its photos and what is nested in it
    /// aren't touched.
    ///
    /// - Returns: Nil if it is there now, or why it can't be. Then nothing has changed.
    static func move(_ db: Database, _ keyword: Keyword, into parentID: Int64?) throws -> CatalogError? {
        // The trigger `prevent_keyword_cycle` refuses it too, but undo has to go on without it.
        let isInside = try Bool.fetchOne(
            db, sql: "\(branchSQL) SELECT EXISTS(SELECT 1 FROM branch WHERE id = ?)", arguments: [keyword.id, parentID]
        ) ?? false
        guard !isInside else { return .invalidKeywordTree }
        if let other = try keywordID(db, named: keyword.name, inside: parentID), other != keyword.id {
            return .keywordNameTaken(by: other)
        }
        try db.execute(sql: "UPDATE keywords SET parent_id = ? WHERE id = ?", arguments: [parentID, keyword.id])
        return nil
    }

    /// A keyword and everything nested in it.
    private static let branchSQL = """
        WITH RECURSIVE branch(id, depth) AS (
            SELECT ?, 0
            UNION ALL SELECT keywords.id, depth + 1 FROM branch JOIN keywords ON keywords.parent_id = branch.id
        )
        """

    /// The photos with any keyword of a branch, each with those that it has.
    private static func fetchPhotos(_ db: Database, inBranch keywordID: Int64) throws -> [KeywordChange.Photo] {
        // Sorted, so that all keywords of a photo come one after the other.
        let rows = try Row.fetchCursor(db, sql: """
            \(branchSQL)
            SELECT links.item_id, links.keyword_id, items.file_size, items.modified_at
            FROM branch
            CROSS JOIN media_item_keywords AS links ON links.keyword_id = branch.id
            CROSS JOIN media_items AS items ON items.id = links.item_id
            ORDER BY links.item_id, links.keyword_id
            """, arguments: [keywordID])
        var photos: [KeywordChange.Photo] = []
        // Photos with the same keywords share one list, as in `changeLinks`.
        var shared: Set<[Int64]> = []
        while let row = try rows.next() {
            let itemID: Int64 = row[0]
            var keywordIDs: [Int64] = [row[1]]
            if let last = photos.last, last.itemID == itemID {
                keywordIDs = last.keywordIDs + keywordIDs
                photos.removeLast()
            }
            photos.append(KeywordChange.Photo(
                itemID: itemID, fileSize: row[2], modifiedAt: row[3],
                keywordIDs: shared.insert(keywordIDs).memberAfterInsert
            ))
        }
        return photos
    }
}
