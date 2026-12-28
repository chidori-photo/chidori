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
        try writeKeywords(AnnotationChange.rename) { db in
            let keyword = try Self.fetchKeyword(db, id: keywordID)
            if let refusal = try Self.rename(db, keyword, to: name) { throw refusal }
            return KeywordRename(keywordID: keywordID, before: keyword.name, after: name)
        }
    }

    public func moveKeyword(_ keywordID: Int64, into parentID: Int64?) throws -> KeywordChange {
        try writeKeywords(AnnotationChange.keywords) { db in
            let keyword = try Self.fetchKeyword(db, id: keywordID)
            if let parentID { try Self.requireKeyword(db, parentID) }
            guard keyword.parentID != parentID else { return KeywordChange(.added) }
            if let refusal = try Self.move(db, keyword, into: parentID) { throw refusal }
            return KeywordChange(
                .added, moves: [.init(keywordID: keywordID, before: keyword.parentID, after: parentID)],
                matchCount: matchCount)
        }
    }

    public func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        try writeKeywords(AnnotationChange.keywords) { db in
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

    /// Changes the name if `KeywordTree` allows it.
    ///
    /// - Returns: Nil if the keyword has it now, or why it can't. Then nothing has changed.
    ///   Undo goes on without it, so this isn't thrown.
    static func rename(_ db: Database, _ keyword: Keyword, to name: KeywordName) throws -> CatalogError? {
        let places = try fetchKeywordPlaces(db)
        do throws(CatalogError) {
            try KeywordTree.checkRename(of: keyword, to: name, among: places)
        } catch {
            return error
        }
        try db.execute(
            sql: "UPDATE keywords SET name = ?, canonical_name = ? WHERE id = ?",
            arguments: [name.text, name.canonicalText, keyword.id]
        )
        return nil
    }

    /// Puts a keyword into another one, or at the top, if `KeywordTree` allows it. Its photos
    /// and what is nested in it aren't touched.
    ///
    /// - Returns: Nil if it is there now, or why it can't be, as in `rename`.
    static func move(_ db: Database, _ keyword: Keyword, into parentID: Int64?) throws -> CatalogError? {
        let places = try fetchKeywordPlaces(db)
        do throws(CatalogError) {
            try KeywordTree.checkMove(of: keyword, into: parentID, among: places)
        } catch {
            return error
        }
        try db.execute(sql: "UPDATE keywords SET parent_id = ? WHERE id = ?", arguments: [parentID, keyword.id])
        return nil
    }

    /// Reads what the rules need of every keyword. The names aren't decoded: one that can't be
    /// read would refuse every change.
    private static func fetchKeywordPlaces(_ db: Database) throws -> [KeywordTree.Place] {
        var places: [KeywordTree.Place] = []
        let rows = try Row.fetchCursor(db, sql: "SELECT id, parent_id, canonical_name FROM keywords")
        while let row = try rows.next() {
            places.append(KeywordTree.Place(id: row[0], parentID: row[1], comparedName: row[2]))
        }
        return places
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
