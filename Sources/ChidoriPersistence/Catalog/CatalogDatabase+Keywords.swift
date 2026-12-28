import GRDB
import ChidoriDomain
import ChidoriServices

/// Keywords and which items have them (decision 0021).
extension CatalogDatabase: KeywordCatalog {
    public func keywordTree() throws -> KeywordTree {
        do {
            return try dbQueue.read { db in
                let rows = try Row.fetchCursor(db, sql: "SELECT id, parent_id, name, canonical_name FROM keywords")
                var keywords: [Keyword] = []
                while let row = try rows.next() {
                    keywords.append(try Self.decodeKeyword(row))
                }
                return try KeywordTree(keywords)
            }
        } catch CatalogError.invalidStoredData, CatalogError.invalidKeywordTree {
            throw CatalogError.invalidStoredData
        } catch {
            throw CatalogError.storageFailure
        }
    }

    public func keywordCounts(ofItems itemIDs: Set<Int64>) throws -> KeywordCounts {
        do {
            let ids = try Self.json(Array(itemIDs))
            return try dbQueue.read { db in
                // Always one row, also without any item.
                let items = try Row.fetchOne(db, sql: Self.itemCountsSQL, arguments: [ids])
                let (count, otherCount): (Int, Int) = (items?[0] ?? 0, items?[1] ?? 0)
                var onPhotos = try Self.keywordCounts(db, ofItems: ids)
                // Usually none or a few, so asking for them once more is much faster than reading
                // the kind of the item for each of its keywords.
                let onOthers = otherCount == 0 ? [:] : try Self.keywordCounts(db, ofItems: items?[2] ?? "[]")
                for (keywordID, count) in onOthers {
                    onPhotos[keywordID] = onPhotos[keywordID].flatMap { $0 > count ? $0 - count : nil }
                }
                return KeywordCounts(
                    photoCount: count - otherCount, otherCount: otherCount, onPhotos: onPhotos, onOthers: onOthers)
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// How many of the items in a JSON array of IDs have each keyword.
    private static func keywordCounts(_ db: Database, ofItems ids: String) throws -> [Int64: Int] {
        var counts: [Int64: Int] = [:]
        let rows = try Row.fetchCursor(db, sql: keywordCountsSQL, arguments: [ids])
        while let row = try rows.next() {
            counts[row[0]] = row[1]
        }
        return counts
    }

    /// Reads a row with the ID, the parent, the name and the canonical name.
    private static func decodeKeyword(_ row: Row) throws -> Keyword {
        let stored: String = row[2]
        // Anything else wasn't written by chidori, and comparing names would give
        // wrong answers.
        guard let name = try? KeywordName(stored), name.text.utf8.elementsEqual(stored.utf8),
              name.canonicalText.utf8.elementsEqual((row[3] as String).utf8) else {
            throw CatalogError.invalidStoredData
        }
        return Keyword(id: row[0], parentID: row[1], name: name)
    }

    static func fetchKeyword(_ db: Database, id: Int64) throws -> Keyword {
        guard let keyword = try findKeyword(db, id: id) else { throw CatalogError.keywordNotFound(id) }
        return keyword
    }

    static func findKeyword(_ db: Database, id: Int64) throws -> Keyword? {
        try Row.fetchOne(
            db, sql: "SELECT id, parent_id, name, canonical_name FROM keywords WHERE id = ?", arguments: [id]
        ).map(decodeKeyword)
    }

    /// The ID of the keyword with this name directly inside `parentID`, or at the top.
    static func keywordID(_ db: Database, named name: KeywordName, inside parentID: Int64?) throws -> Int64? {
        // NULL never equals NULL, so the top level has a query of its own. Each uses
        // one of the two unique indexes.
        if let parentID {
            try Int64.fetchOne(
                db, sql: "SELECT id FROM keywords WHERE parent_id = ? AND canonical_name = ?",
                arguments: [parentID, name.canonicalText]
            )
        } else {
            try Int64.fetchOne(
                db, sql: "SELECT id FROM keywords WHERE parent_id IS NULL AND canonical_name = ?",
                arguments: [name.canonicalText]
            )
        }
    }

    /// Goes through the item IDs in a JSON array and finds the keywords of each in the
    /// primary key. Without `CROSS JOIN`, SQLite could read all links instead.
    static let keywordCountsSQL = """
        SELECT links.keyword_id, COUNT(*)
        FROM json_each(?) AS selected
        CROSS JOIN media_item_keywords AS links ON links.item_id = selected.value
        GROUP BY links.keyword_id
        """

    /// How many of these items there are, how many of them can't get keywords, and the IDs of
    /// those as a JSON array, all in one pass.
    static let itemCountsSQL = """
        SELECT COUNT(*), COUNT(*) FILTER (WHERE \(cannotGetKeywordsSQL)),
            json_group_array(items.id) FILTER (WHERE \(cannotGetKeywordsSQL))
        FROM json_each(?) AS selected
        CROSS JOIN media_items AS items ON items.id = selected.value
        """

    /// The rule of `MediaKind.canGetKeywords`, written out from there.
    private static let cannotGetKeywordsSQL = "items.kind IN (\(MediaKind.allCases.filter { !$0.canGetKeywords }.map { "'\($0.rawValue)'" }.joined(separator: ", ")))"

    public func addKeywords(
        _ choices: [KeywordChoice], moving moves: [KeywordMove], to shown: [MediaItem]
    ) throws -> KeywordChange {
        guard !choices.isEmpty, !shown.isEmpty else {
            guard moves.isEmpty else { throw CatalogError.invalidKeywordMoves }
            return KeywordChange(.added)
        }
        guard Set(moves.map(\.keywordID)).count == moves.count else { throw CatalogError.invalidKeywordMoves }
        return try writeKeywords(AnnotationChange.keywords) { db in
            // As they are now, because the window can be behind.
            let items = try Self.fetchItemsStillInPlace(db, shown).filter(\.canGetKeywords)
            guard !items.isEmpty else { throw CatalogError.noItemCanGetKeywords }
            var newKeywords: [Keyword] = []
            var moved: [KeywordChange.Move] = []
            var leftPlaces: [Keyword] = []
            for move in moves {
                let parentID = try Self.findOrCreateKeyword(db, move.target, newKeywords: &newKeywords)
                let keyword = try Self.fetchKeyword(db, id: move.keywordID)
                guard keyword.parentID != parentID else { continue }
                if let refusal = try Self.move(db, keyword, into: parentID) { throw refusal }
                moved.append(.init(keywordID: keyword.id, before: keyword.parentID, after: parentID))
                leftPlaces.append(keyword)
            }
            var keywordIDs: [Int64] = []
            for choice in choices {
                let id = try Self.findOrCreateKeyword(db, choice, newKeywords: &newKeywords)
                if !keywordIDs.contains(id) { keywordIDs.append(id) }
            }
            // Undo couldn't put the moved one back before the new one is gone, nor redo the other
            // way around.
            guard !leftPlaces.contains(where: { left in newKeywords.contains { $0.hasSamePlace(as: left) } }) else {
                throw CatalogError.invalidKeywordTree
            }
            let photos = try Self.changeLinks(db, .added, items.map { .init($0, keywordIDs: keywordIDs) })
            noteGiven(to: items, photos)
            return KeywordChange(
                .added, photos: photos, newKeywords: newKeywords, moves: moved, matchCount: matchCount,
                leftOutCount: shown.count - items.count)
        }
    }

    public func removeKeyword(_ keywordID: Int64, from shown: [MediaItem]) throws -> KeywordChange {
        guard !shown.isEmpty else {
            return KeywordChange(.removed)
        }
        return try writeKeywords(AnnotationChange.keywords) { db in
            let items = try Self.fetchItemsStillInPlace(db, shown)
            try Self.requireKeyword(db, keywordID)
            let keywordIDs = [keywordID]
            let photos = try Self.changeLinks(db, .removed, items.map { .init($0, keywordIDs: keywordIDs) })
            let others = Set(items.lazy.filter { !$0.canGetKeywords }.map(\.id))
            return KeywordChange(
                .removed, photos: photos, matchCount: matchCount,
                otherCount: others.isEmpty ? 0 : photos.count { others.contains($0.itemID) })
        }
    }

    /// Gives `itemID` the keywords of another item, which then has none and can be
    /// removed. SQLite refuses to delete an item that still has keywords. Returns all that
    /// the other item had.
    static func handOverKeywords(_ db: Database, from oldItemID: Int64, to itemID: Int64) throws -> [Int64] {
        let keywordIDs = try Int64.fetchAll(
            db, sql: "SELECT keyword_id FROM media_item_keywords WHERE item_id = ?", arguments: [oldItemID]
        )
        try db.execute(
            sql: """
                INSERT INTO media_item_keywords (item_id, keyword_id)
                SELECT ?, keyword_id FROM media_item_keywords WHERE item_id = ?
                ON CONFLICT DO NOTHING
                """,
            arguments: [itemID, oldItemID]
        )
        try db.execute(sql: "DELETE FROM media_item_keywords WHERE item_id = ?", arguments: [oldItemID])
        return keywordIDs
    }

    /// Runs one change by the user. If it throws, GRDB undoes everything it wrote.
    /// - Parameter kind: Makes one of the changes that can be undone of what `change` returns.
    func writeKeywords<Change>(
        _ kind: (Change) -> AnnotationChange, _ change: (Database) throws -> Change
    ) throws -> Change {
        try writeKeywords { db in
            let changed = try change(db)
            noteWork(db, kind(changed).workCount)
            return changed
        }
    }

    func writeKeywords<Value>(_ change: (Database) throws -> Value) throws -> Value {
        do {
            return try dbQueue.write(change)
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// For a change that is written now. Call it inside the transaction.
    var matchCount: Int { matches.withLock(\.count) }

    /// Gives each photo its keywords, or takes them away. Returns the photos for which
    /// that did something, with the keywords that they really got or lost.
    static func changeLinks(
        _ db: Database, _ kind: KeywordChange.Kind, _ photos: [KeywordChange.Photo]
    ) throws -> [KeywordChange.Photo] {
        let sql = switch kind {
        case .added: "INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (?, ?) ON CONFLICT DO NOTHING"
        case .removed: "DELETE FROM media_item_keywords WHERE item_id = ? AND keyword_id = ?"
        }
        // Prepared once for thousands of photos.
        let statement = try db.makeStatement(sql: sql)
        // Equal arrays that were made for each photo would take more memory than the
        // photos. `insert` returns the one that is already there.
        var shared: Set<[Int64]> = []
        return try photos.compactMap { photo in
            let changed = try photo.keywordIDs.filter { keywordID in
                try statement.execute(arguments: [photo.itemID, keywordID])
                return db.changesCount > 0
            }
            guard !changed.isEmpty else { return nil }
            return KeywordChange.Photo(
                itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                keywordIDs: shared.insert(changed).memberAfterInsert
            )
        }
    }

    static func requireKeyword(_ db: Database, _ id: Int64) throws {
        guard try Bool.fetchOne(
            db, sql: "SELECT EXISTS(SELECT 1 FROM keywords WHERE id = ?)", arguments: [id]
        ) ?? false else {
            throw CatalogError.keywordNotFound(id)
        }
    }

    /// Returns the ID of the chosen keyword. Names that are missing on the way to a new
    /// one are created and added to `newKeywords`.
    static func findOrCreateKeyword(
        _ db: Database, _ choice: KeywordChoice, newKeywords: inout [Keyword]
    ) throws -> Int64 {
        switch choice {
        case .existing(let id):
            try requireKeyword(db, id)
            return id
        case .new(let path, let parentID):
            if let parentID { try requireKeyword(db, parentID) }
            // Every further name goes inside the one before. `reduce` hands each
            // result on to the next call.
            let first = try findOrCreateKeyword(db, path.first, inside: parentID, newKeywords: &newKeywords)
            return try path.rest.reduce(first) { parent, name in
                try findOrCreateKeyword(db, name, inside: parent, newKeywords: &newKeywords)
            }
        }
    }

    private static func findOrCreateKeyword(
        _ db: Database, _ name: KeywordName, inside parentID: Int64?, newKeywords: inout [Keyword]
    ) throws -> Int64 {
        if let known = try keywordID(db, named: name, inside: parentID) { return known }
        try db.execute(
            sql: "INSERT INTO keywords (parent_id, name, canonical_name) VALUES (?, ?, ?)",
            arguments: [parentID, name.text, name.canonicalText]
        )
        let keyword = Keyword(id: db.lastInsertedRowID, parentID: parentID, name: name)
        newKeywords.append(keyword)
        return keyword.id
    }
}

private extension KeywordChange.Photo {
    init(_ item: MediaItem, keywordIDs: [Int64]) {
        self.init(
            itemID: item.id, fileSize: item.fileSize, modifiedAt: item.modifiedAt, keywordIDs: keywordIDs
        )
    }
}
