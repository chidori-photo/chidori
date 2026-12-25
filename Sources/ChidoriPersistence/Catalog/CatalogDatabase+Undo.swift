import GRDB
import ChidoriDomain
import ChidoriServices

/// Undoing changes to labels and keywords (decision 0021, section 4).
extension CatalogDatabase {
    public func undo(_ change: AnnotationChange) throws -> UndoneChange {
        do {
            return try dbQueue.write { db in
                switch change {
                case .colorLabels(let change): try undo(db, change)
                case .keywords(let change): try undo(db, change)
                case .rename(let rename): try Self.undo(db, rename)
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    private func undo(_ db: Database, _ change: ColorLabelChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        let photos = try photosWithSameFile(db, change.photos, madeAt: change.madeAt).same
        var leftOutCount = change.photos.count - photos.count
        let read = try db.makeStatement(sql: "SELECT color_label FROM media_items WHERE id = ?")
        let write = try db.makeStatement(sql: "UPDATE media_items SET color_label = ? WHERE id = ?")
        let restored: [ColorLabelChange.Photo] = try photos.compactMap { photo in
            let now = try String.fetchOne(read, arguments: [photo.itemID]).map { stored in
                guard let label = Label(rawValue: stored) else { throw CatalogError.invalidStoredData }
                return label
            }
            guard now != photo.before else { return nil }
            // Another label, or the same one once more, is from a match. The user gave it to
            // the other item, which this change had nothing to do with.
            guard now == photo.after, !matches.broughtLabel(toItem: photo.itemID, after: change.matchCount) else {
                leftOutCount += 1
                return nil
            }
            try write.execute(arguments: [photo.before?.rawValue, photo.itemID])
            try updateGiven(db, itemID: photo.itemID, madeAt: change.madeAt) { given in
                if !change.isUndo {
                    if let label = photo.after { given.takeBack(label) }
                } else if let label = photo.before {
                    given.give(label, replacing: photo.after)
                }
            }
            return .init(
                itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                before: photo.after, after: photo.before
            )
        }
        return UndoneChange(
            change: .colorLabels(ColorLabelChange(
                photos: restored, matchCount: matches.count, madeAt: change.madeAt, isUndo: !change.isUndo
            )),
            leftOutCount: leftOutCount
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

    private func undo(_ db: Database, _ change: KeywordChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        var existing = Set(try Int64.fetchAll(db, sql: "SELECT id FROM keywords"))
        // First, so that the photos can get them back.
        let restored = try Self.restoreKeywords(db, change.deletedKeywords, existing: &existing)
        var (photos, others) = try photosWithSameFile(db, change.photos, madeAt: change.madeAt)
        var leftOutCount = change.photos.count - photos.count
        var leftOutOtherCount = others.count - photos.count { others.contains($0.itemID) }
        func isLeftOut(_ keywordID: Int64, _ photo: KeywordChange.Photo) -> Bool {
            switch change.kind {
            // The user also gave it to the item that a match removed, so it stays.
            case .added: matches.broughtKeyword(keywordID, toItem: photo.itemID, after: change.matchCount)
            case .removed: !existing.contains(keywordID)
            }
        }
        photos = photos.map { photo in
            guard photo.keywordIDs.contains(where: { isLeftOut($0, photo) }) else { return photo }
            leftOutCount += 1
            if others.contains(photo.itemID) { leftOutOtherCount += 1 }
            return KeywordChange.Photo(
                itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                keywordIDs: photo.keywordIDs.filter { !isLeftOut($0, photo) }
            )
        }
        let kind: KeywordChange.Kind = change.kind == .added ? .removed : .added
        let changed = try Self.changeLinks(db, kind, photos)
        // Only keywords that the user gave, and not those that they took away.
        if (change.kind == .added) != change.isUndo {
            for photo in changed {
                try updateGiven(db, itemID: photo.itemID, madeAt: change.madeAt) { given in
                    if change.isUndo {
                        given.give(keywordIDs: photo.keywordIDs)
                    } else {
                        given.takeBack(keywordIDs: photo.keywordIDs)
                    }
                }
            }
        }
        // Before the new keywords are deleted, because one can be what they were moved into.
        let (moves, notMoved) = try Self.moveBack(db, change.moves)
        let deleted = try Self.deleteUnusedKeywords(db, change.newKeywords.filter { existing.contains($0.id) })
        return UndoneChange(
            change: .keywords(KeywordChange(
                kind, photos: changed, newKeywords: restored, deletedKeywords: deleted, moves: moves,
                matchCount: matches.count, madeAt: change.madeAt, isUndo: !change.isUndo, otherCount: changed.count { others.contains($0.itemID) }
            )),
            leftOutCount: leftOutCount,
            leftOutOtherCount: leftOutOtherCount,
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

    /// Leaves out those that are gone from the catalog, have another file by now, or turned out
    /// to be another photo than the one that the change was for. `others` are the IDs of all that can't get keywords, with those that have another file.
    private func photosWithSameFile<Photo: ChangedPhoto>(
        _ db: Database, _ photos: [Photo], madeAt: Int
    ) throws -> (same: [Photo], others: Set<Int64>) {
        let statement = try db.makeStatement(sql: "SELECT file_size, modified_at, kind FROM media_items WHERE id = ?")
        let matches = matches.withLock { $0 }
        var others: Set<Int64> = []
        let same = try photos.filter { photo in
            guard let row = try Row.fetchOne(statement, arguments: [photo.itemID]) else { return false }
            if MediaKind(rawValue: row[2])?.canGetKeywords == false { others.insert(photo.itemID) }
            return photo.hasSameFile(size: row[0], modifiedAt: row[1])
                && !matches.wasForOtherPhoto(photo.itemID, madeAt: madeAt)
        }
        return (same, others)
    }
}
