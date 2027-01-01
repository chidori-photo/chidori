import GRDB
import ChidoriDomain
import ChidoriServices

/// Undoing what the user changed, and above all labels, ratings and keywords (decision 0021, section 4).
extension CatalogDatabase {
    public func undo(_ change: UndoableChange) throws -> UndoneChange {
        try writeCatalog { db in
            let undone = switch change {
            case .colorLabels(let change): try undo(db, change)
            case .ratings(let change): try undo(db, change)
            case .keywords(let change): try undo(db, change)
            case .rename(let rename): try Self.undo(db, rename)
            case .folderLabels(let change): try Self.undo(db, change)
            case .collections(let change): try Self.undo(db, change)
            }
            noteWork(db, undone.change.workCount)
            return undone
        }
    }

    private func undo(_ db: Database, _ change: ColorLabelChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        let answer = UndoRule(items: try Self.itemsNow(db, change.photos), matches: matches).undo(change)
        let write = try db.makeStatement(sql: "UPDATE media_items SET color_label = ? WHERE id = ?")
        for photo in answer.restored {
            try write.execute(arguments: [photo.after?.rawValue, photo.itemID])
        }
        return UndoneChange(
            change: .colorLabels(ColorLabelChange(photos: answer.restored, matchCount: matches.count)),
            leftOutCount: answer.leftOut.count
        )
    }

    private func undo(_ db: Database, _ change: RatingChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        let items = try Self.itemsNow(db, change.photos)
        let answer = UndoRule(items: items, matches: matches).undo(change)
        try Self.saveRatings(db, answer.restored)
        return UndoneChange(
            change: .ratings(RatingChange(
                photos: answer.restored, matchCount: matches.count,
                otherCount: answer.restored.count { items[$0.itemID]?.canGetKeywords == false }
            )),
            leftOutCount: answer.leftOut.count,
            leftOutOtherCount: answer.leftOutOtherCount
        )
    }

    private static func undo(_ db: Database, _ rename: KeywordRename) throws -> UndoneChange {
        guard let keyword = try findKeyword(db, id: rename.keywordID) else {
            // Nothing to do, and the step is used up.
            return UndoneChange(
                change: .rename(KeywordRename(
                    keywordID: rename.keywordID, before: rename.before, after: rename.before
                )),
                leftOutCount: 0
            )
        }
        let isTaken = try Self.rename(db, keyword, to: rename.before) != nil
        return UndoneChange(
            change: .rename(KeywordRename(
                keywordID: keyword.id, before: keyword.name, after: isTaken ? keyword.name : rename.before
            )),
            leftOutCount: 0,
            takenName: isTaken ? rename.before : nil
        )
    }

    /// A missing folder gets its label back too, because it is still in the catalog.
    private static func undo(_ db: Database, _ change: FolderLabelChange) throws -> UndoneChange {
        let rows = try Row.fetchAll(db, sql: """
            SELECT folders.id, folders.color_label
            FROM json_each(?) AS changed CROSS JOIN folders ON folders.id = changed.value
            """, arguments: [try json(change.folders.map(\.folderID))])
        var labels: [Int64: Label?] = [:]
        for row in rows { labels.updateValue(try label(stored: row[1]), forKey: row[0]) }
        let (restored, leftOutCount) = UndoRule.undo(change, now: labels)
        let write = try db.makeStatement(sql: "UPDATE folders SET color_label = ? WHERE id = ?")
        for folder in restored.folders {
            try write.execute(arguments: [folder.after?.rawValue, folder.folderID])
        }
        return UndoneChange(change: .folderLabels(restored), leftOutCount: leftOutCount)
    }

    private static func label(stored: String?) throws -> Label? {
        try stored.map { stored in
            guard let label = Label(rawValue: stored) else { throw CatalogError.invalidStoredData }
            return label
        }
    }

    private func undo(_ db: Database, _ change: KeywordChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        var existing = Set(try Int64.fetchAll(db, sql: "SELECT id FROM keywords"))
        // First, so that the photos can get them back.
        let restored = try Self.restoreKeywords(db, change.deletedKeywords, existing: &existing)
        let items = try Self.itemsNow(db, change.photos)
        let answer = UndoRule(items: items, matches: matches).undo(change, existing: existing)
        let kind: KeywordChange.Kind = change.kind == .added ? .removed : .added
        let changed = try Self.changeLinks(db, kind, answer.restored)
        // Before the new keywords are deleted, because one can be what they were moved into.
        let (moves, notMoved) = try Self.moveBack(db, change.moves)
        let deleted = try Self.deleteUnusedKeywords(db, change.newKeywords.filter { existing.contains($0.id) })
        return UndoneChange(
            change: .keywords(KeywordChange(
                kind, photos: changed, newKeywords: restored, deletedKeywords: deleted, moves: moves,
                matchCount: matches.count, otherCount: changed.count { items[$0.itemID]?.canGetKeywords == false }
            )),
            leftOutCount: answer.leftOut.count,
            leftOutOtherCount: answer.leftOutOtherCount,
            newNames: zip(change.deletedKeywords, restored).filter { $0.name != $1.name }.map {
                KeywordRename(keywordID: $0.id, before: $0.name, after: $1.name)
            },
            notMoved: notMoved
        )
    }

    /// Puts moved keywords back to where they were, the last one first. Returns the names of
    /// those that have to stay where they are.
    private static func moveBack(
        _ db: Database, _ moves: [KeywordChange.Move]
    ) throws -> (moves: [KeywordChange.Move], notMoved: [KeywordName]) {
        var (done, notMoved): ([KeywordChange.Move], [KeywordName]) = ([], [])
        for move in moves.reversed() {
            guard let keyword = try findKeyword(db, id: move.keywordID), keyword.parentID != move.before else {
                continue
            }
            let hasPlace = try move.before.map { try findKeyword(db, id: $0) != nil } ?? true
            if hasPlace, try Self.move(db, keyword, into: move.before) == nil {
                done.append(.init(keywordID: keyword.id, before: keyword.parentID, after: move.before))
            } else {
                notMoved.append(keyword.name)
            }
        }
        return (done, notMoved)
    }

    /// Puts deleted keywords back, each of which has to come after its parent, and adds
    /// them to `existing`. Returns all of them as they are now.
    ///
    /// They get their old IDs, which are free because SQLite never gives one out again. If
    /// the name is taken by now, they get a number. This can't be refused: the photos need
    /// their keyword back, and the steps before this one name its ID.
    private static func restoreKeywords(
        _ db: Database, _ keywords: [Keyword], existing: inout Set<Int64>
    ) throws -> [Keyword] {
        try keywords.map { deleted in
            // Without its parent, it comes back at the top.
            let parentID = deleted.parentID.flatMap { existing.contains($0) ? $0 : nil }
            let name = try deleted.name.firstFree { try keywordID(db, named: $0, inside: parentID) != nil }
            try db.execute(
                sql: "INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (?, ?, ?, ?)",
                arguments: [deleted.id, parentID, name.text, name.canonicalText]
            )
            existing.insert(deleted.id)
            return Keyword(id: deleted.id, parentID: parentID, name: name)
        }
    }

    /// Deletes those of `keywords` that no photo has and that no other keyword is inside.
    /// Returns them in the same order, as they were at the end: they can have another
    /// name by now. Each has to come after its parent.
    private static func deleteUnusedKeywords(_ db: Database, _ keywords: [Keyword]) throws -> [Keyword] {
        // The innermost first, because a parent is used as long as they are there.
        try keywords.reversed().compactMap { keyword in
            let now = try fetchKeyword(db, id: keyword.id)
            try db.execute(
                sql: """
                    DELETE FROM keywords WHERE id = ?1
                        AND NOT EXISTS (SELECT 1 FROM media_item_keywords WHERE keyword_id = ?1)
                        AND NOT EXISTS (SELECT 1 FROM keywords AS nested WHERE nested.parent_id = ?1)
                    """,
                arguments: [keyword.id]
            )
            return db.changesCount > 0 ? now : nil
        }.reversed()
    }

    /// What `UndoRule` asks about the items of these photos, read with one query for all of
    /// them. Those that are gone from the catalog aren't there.
    private static func itemsNow(_ db: Database, _ photos: [some ChangedPhoto]) throws -> [Int64: UndoRule.Item] {
        var items = [Int64: UndoRule.Item](minimumCapacity: photos.count)
        let rows = try Row.fetchCursor(db, sql: itemsNowSQL, arguments: [try json(photos.map(\.itemID))])
        while let row = try rows.next() {
            let label = try (row[3] as String?).map { stored in
                guard let label = Label(rawValue: stored) else { throw CatalogError.invalidStoredData }
                return label
            }
            guard let rating = Rating(stored: row[5]) else { throw CatalogError.invalidStoredData }
            items[row[0]] = UndoRule.Item(
                fileSize: row[1], modifiedAt: row[2], colorLabel: label, rating: rating,
                canGetKeywords: MediaKind(rawValue: row[4])?.canGetKeywords != false
            )
        }
        return items
    }

    /// Goes through the IDs in a JSON array and looks up the item of each.
    static let itemsNowSQL = """
        SELECT items.id, items.file_size, items.modified_at, items.color_label, items.kind, items.rating
        FROM json_each(?) AS changed CROSS JOIN media_items AS items ON items.id = changed.value
        """
}
