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
                case .rename: throw CatalogError.storageFailure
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
        let photos = try Self.photosWithSameFile(db, change.photos)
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
            return .init(
                itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt,
                before: photo.after, after: photo.before
            )
        }
        return UndoneChange(
            change: .colorLabels(ColorLabelChange(photos: restored, matchCount: matches.count)),
            leftOutCount: leftOutCount
        )
    }

    private func undo(_ db: Database, _ change: KeywordChange) throws -> UndoneChange {
        let matches = matches.withLock { $0 }
        var photos = try Self.photosWithSameFile(db, change.photos)
        var leftOutCount = change.photos.count - photos.count
        let undone: KeywordChange
        switch change.kind {
        case .added:
            // The user also gave these to the item that a match removed, so they stay.
            if matches.count > change.matchCount {
                photos = photos.map { photo in
                    let own = photo.keywordIDs.filter {
                        !matches.broughtKeyword($0, toItem: photo.itemID, after: change.matchCount)
                    }
                    if own.count < photo.keywordIDs.count { leftOutCount += 1 }
                    return KeywordChange.Photo(
                        itemID: photo.itemID, fileSize: photo.fileSize, modifiedAt: photo.modifiedAt, keywordIDs: own
                    )
                }
            }
            let changed = try Self.changeLinks(db, .removed, photos)
            undone = KeywordChange(
                .removed, photos: changed, deletedKeywords: try Self.deleteUnusedKeywords(db, change.newKeywords),
                matchCount: matches.count
            )
        case .removed:
            // Each comes after its parent, and before its links. SQLite never gives an
            // ID out again, so the old ones are free.
            for keyword in change.deletedKeywords {
                try db.execute(
                    sql: "INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (?, ?, ?, ?)",
                    arguments: [keyword.id, keyword.parentID, keyword.name.text, keyword.name.canonicalText]
                )
            }
            undone = KeywordChange(
                .added, photos: try Self.changeLinks(db, .added, photos), newKeywords: change.deletedKeywords,
                matchCount: matches.count
            )
        }
        return UndoneChange(change: .keywords(undone), leftOutCount: leftOutCount)
    }

    /// Deletes those of `keywords` that no photo has and that no other keyword is inside,
    /// and returns them in the same order. Each has to come after its parent.
    private static func deleteUnusedKeywords(_ db: Database, _ keywords: [Keyword]) throws -> [Keyword] {
        // The innermost first, because a parent is used as long as they are there.
        try keywords.reversed().filter { keyword in
            try db.execute(
                sql: """
                    DELETE FROM keywords WHERE id = ?1
                        AND NOT EXISTS (SELECT 1 FROM media_item_keywords WHERE keyword_id = ?1)
                        AND NOT EXISTS (SELECT 1 FROM keywords AS nested WHERE nested.parent_id = ?1)
                    """,
                arguments: [keyword.id]
            )
            return db.changesCount > 0
        }.reversed()
    }

    /// Leaves out those that are gone from the catalog or have another file by now.
    private static func photosWithSameFile<Photo: ChangedPhoto>(
        _ db: Database, _ photos: [Photo]
    ) throws -> [Photo] {
        let statement = try db.makeStatement(sql: "SELECT file_size, modified_at FROM media_items WHERE id = ?")
        return try photos.filter { photo in
            guard let row = try Row.fetchOne(statement, arguments: [photo.itemID]) else { return false }
            return photo.hasSameFile(size: row[0], modifiedAt: row[1])
        }
    }
}
