import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// What the user gives a photo is for the file in its place, also if that is another photo
/// than the catalog knows there (decision 0017, section 8; issue #513).
///
/// Two columns of `media_items` remember it until the file was read. `unread_change` is
/// `MediaItem.unreadChange`, and `given_annotations` has the `GivenAnnotations` as JSON. An item
/// that goes missing loses both (`markMediaItemsMissing`): its file is gone, so nobody can find
/// out anymore which photo the user saw.
extension CatalogDatabase {
    /// `given_annotations` as it is stored.
    private struct Stored: Codable {
        let hadAny: Bool
        /// Each with the label it replaced, if that one has to go back.
        let labels: [[String?]]
        /// How often, by keyword ID.
        let keywords: [String: Int]

        init(_ given: GivenAnnotations) {
            hadAny = given.hadAny
            labels = given.labels.map { [$0.label.rawValue, $0.replaced?.rawValue] }
            keywords = Dictionary(uniqueKeysWithValues: given.keywordCounts.map { (String($0), $1) })
        }

        /// Nil if it isn't valid.
        var given: GivenAnnotations? {
            var givenLabels: [GivenAnnotations.GivenLabel] = []
            for pair in labels {
                guard pair.count == 2, let label = pair[0].flatMap(Label.init(rawValue:)) else { return nil }
                let replaced = pair[1].flatMap(Label.init(rawValue:))
                guard (replaced == nil) == (pair[1] == nil) else { return nil }
                givenLabels.append(.init(label, replacing: replaced))
            }
            var counts: [Int64: Int] = [:]
            for (key, count) in keywords {
                guard let id = Int64(key), count > 0 else { return nil }
                counts[id] = count
            }
            return GivenAnnotations(hadAny: hadAny, labels: givenLabels, keywordCounts: counts)
        }
    }

    private static func json(_ given: GivenAnnotations) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(Stored(given)), as: UTF8.self)
    }

    private static func fetchGiven(_ db: Database, itemID: Int64) throws -> GivenAnnotations? {
        let sql = "SELECT given_annotations FROM media_items WHERE id = ?"
        // Two optionals: there may be no row, or nothing in it.
        guard let json = try String.fetchOne(db.cachedStatement(sql: sql), arguments: [itemID]) else {
            return nil
        }
        guard let given = try? JSONDecoder().decode(Stored.self, from: Data(json.utf8)).given else {
            throw CatalogError.invalidStoredData
        }
        return given
    }

    /// Writes down that the user gave these items a label or keywords. Call it in the same
    /// transaction, but before the change gets its `matchCount`.
    ///
    /// A missing item has no file, so what it gets is for the photo that it had, and nothing is
    /// written down.
    ///
    /// - Parameters:
    ///   - items: As they were before the change.
    ///   - give: Adds what the item got.
    /// - Returns: The number of the change, `MediaItem.unreadChange`.
    @discardableResult
    func noteGiven(
        _ db: Database, to items: [MediaItem], _ give: (MediaItem, inout GivenAnnotations) -> Void
    ) throws -> Int64 {
        // Later than each one before, also after a restart.
        let number = lastUnreadChange.withLock { last in
            last = max(last + 1, clock.nowMilliseconds())
            return last
        }
        let update = try db.makeStatement(
            sql: "UPDATE media_items SET unread_change = ?, given_annotations = ? WHERE id = ?"
        )
        // Nearly all photos of a selection get the same.
        var known: [GivenAnnotations: String] = [:]
        let present = items.filter { !$0.isMissing }
        for item in present {
            var given = item.unreadChange == nil
                ? GivenAnnotations(hadAny: item.isAnnotated)
                : try Self.fetchGiven(db, itemID: item.id) ?? GivenAnnotations(hadAny: item.isAnnotated)
            give(item, &given)
            let json = try known[given] ?? Self.json(given)
            known[given] = json
            try update.execute(arguments: [number, json, item.id])
        }
        matches.withLock { $0.startUnread(present.filter { $0.unreadChange == nil }.map(\.id)) }
        return number
    }

    /// Undo or redo changed what an item has. If the user made that change after the item's file
    /// was last read, what was given since then changes with it.
    ///
    /// - Parameter madeAt: `ColorLabelChange.madeAt` or that of the keywords.
    func updateGiven(
        _ db: Database, itemID: Int64, madeAt: Int, _ change: (inout GivenAnnotations) -> Void
    ) throws {
        guard matches.withLock({ $0.isUnread(itemID, since: madeAt) }),
              var given = try Self.fetchGiven(db, itemID: itemID) else {
            return
        }
        change(&given)
        try db.execute(
            sql: "UPDATE media_items SET given_annotations = ? WHERE id = ?",
            arguments: [Self.json(given), itemID]
        )
    }

    public func confirmFingerprints(of items: [MediaItem]) throws {
        do {
            try dbQueue.write { db in
                for item in items {
                    guard let change = item.unreadChange else { continue }
                    try endUnread(db, itemID: item.id, change: change)
                }
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Writes down that an item still has the photo of its fingerprint, unless the user gave it
    /// something since `change`. Returns whether that was so.
    @discardableResult
    func endUnread(_ db: Database, itemID: Int64, change: Int64) throws -> Bool {
        try db.execute(
            sql: """
                UPDATE media_items SET unread_change = NULL, given_annotations = NULL
                WHERE id = ? AND unread_change = ?
                """,
            arguments: [itemID, change]
        )
        guard db.changesCount > 0 else {
            return false
        }
        db.afterNextTransaction { _ in self.matches.withLock { $0.endUnread(itemID) } }
        return true
    }

    public func replacePhoto(of item: MediaItem, with draft: MediaItemDraft) throws -> Int64? {
        do {
            return try dbQueue.write { db in
                // Matching may have removed it.
                let id = try Int64.fetchOne(db, sql: "SELECT id FROM media_items WHERE id = ?", arguments: [item.id])
                guard let now = try id.map({ try Self.fetchMediaItem(db, id: $0) }),
                      !now.isMissing, now.isStillInPlace(item), now.unreadChange == draft.unreadChange,
                      KnownFile(now).hasOtherFingerprint(than: draft.contentFingerprint) else {
                    return nil
                }
                if now.unreadChange != nil {
                    guard now.isAnnotated else {
                        return nil
                    }
                    if let id = try takeFile(db, now, draft) {
                        return id
                    }
                }
                if now.isAnnotated {
                    try Self.markMediaItemsMissing(db, ids: [now.id])
                } else {
                    try db.execute(sql: "DELETE FROM media_items WHERE id = ?", arguments: [now.id])
                }
                return try insertNewItem(db, inPlaceOf: now, draft)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Gives the file in an item's place, which is another photo than the item had, what the
    /// user gave to it. Returns the item that has it now, or nil if there is nothing that the
    /// user still wants there.
    ///
    /// If the item had nothing before, it stands for the photo in the file from now on, with
    /// the same ID. Otherwise it goes missing with what it had, and the file gets a new item.
    /// If the user has taken away all that it had, it is removed. It can't take the file then
    /// either, because undo could give it a label back that the first photo had.
    ///
    /// Either way the item with the file counts as new, because it may be a photo that is
    /// missing elsewhere.
    func takeFile(_ db: Database, _ item: MediaItem, _ draft: MediaItemDraft) throws -> Int64? {
        let (hadAny, first, inFile) = try owners(db, ofAnnotationsOf: item)
        let keepsFirstPhoto = inFile.isEmpty || hadAny
        db.afterNextTransaction { _ in
            self.matches.withLock { $0.foundOtherPhoto(inPlaceOf: item.id, keepsFirstPhoto: keepsFirstPhoto) }
        }
        try db.execute(
            sql: "UPDATE media_items SET unread_change = NULL, given_annotations = NULL, color_label = ? WHERE id = ?",
            arguments: [(keepsFirstPhoto ? first : inFile).label?.rawValue, item.id]
        )
        guard !inFile.isEmpty else {
            return nil
        }
        if !keepsFirstPhoto {
            let details = Self.details(of: draft)
            try db.execute(
                sql: "UPDATE media_items SET \(details.map { "\($0.column) = ?" }.joined(separator: ", ")) WHERE id = ?",
                arguments: StatementArguments(details.map(\.value) + [item.id])
            )
            return item.id
        }
        try Self.markMediaItemsMissing(db, ids: [item.id])
        let newID = try insertNewItem(db, inPlaceOf: item, draft)
        try db.execute(
            sql: "UPDATE media_items SET color_label = ? WHERE id = ?", arguments: [inFile.label?.rawValue, newID]
        )
        let keywords = try Self.json(inFile.keywordIDs.sorted())
        try db.execute(
            sql: "INSERT INTO media_item_keywords (item_id, keyword_id) SELECT ?, value FROM json_each(?)",
            arguments: [newID, keywords]
        )
        try db.execute(
            sql: "DELETE FROM media_item_keywords WHERE item_id = ? AND keyword_id IN (SELECT value FROM json_each(?))",
            arguments: [item.id, keywords]
        )
        if first.isEmpty {
            try db.execute(sql: "DELETE FROM media_items WHERE id = ?", arguments: [item.id])
        }
        return newID
    }

    /// What a file says about its item, by column. The item counts as new.
    private static func details(
        of draft: MediaItemDraft
    ) -> [(column: String, value: (any DatabaseValueConvertible)?)] {
        let columns = metadataColumns(for: draft.metadata)
        return [
            ("kind", draft.kind.rawValue), ("capture_date", columns.captureDate), ("width", columns.width),
            ("height", columns.height), ("orientation", columns.orientation),
            ("duration_ms", columns.durationMilliseconds), ("codec", columns.codec),
            ("modified_at", draft.modifiedAt), ("quick_hash", quickHash(of: draft.contentFingerprint)),
            ("is_provisional", draft.fileSize > 0),
        ]
    }

    /// Adds an item for the file in the place of another one, which has left it.
    private func insertNewItem(_ db: Database, inPlaceOf item: MediaItem, _ draft: MediaItemDraft) throws -> Int64 {
        let values = Self.details(of: draft) + [
            ("folder_id", item.folderID), ("display_name", item.displayName),
            ("canonical_name", item.path.canonicalName), ("other_name", item.otherName),
            ("file_size", draft.fileSize), ("date_added", draft.dateAdded),
        ]
        try db.execute(
            sql: """
                INSERT INTO media_items (\(values.map(\.column).joined(separator: ", ")))
                VALUES (\(values.map { _ in "?" }.joined(separator: ", ")))
                """,
            arguments: StatementArguments(values.map(\.value))
        )
        return db.lastInsertedRowID
    }

    /// What of an unread item belongs to the photo that it had first, and what to the one in
    /// its place.
    private func owners(
        _ db: Database, ofAnnotationsOf item: MediaItem
    ) throws -> (hadAny: Bool, first: Annotations, inFile: Annotations) {
        guard let given = try Self.fetchGiven(db, itemID: item.id) else {
            throw CatalogError.invalidStoredData
        }
        let (first, inFile) = given.divide(Annotations(label: item.colorLabel, keywordIDs: try Int64.fetchSet(
            db, sql: "SELECT keyword_id FROM media_item_keywords WHERE item_id = ?", arguments: [item.id]
        )))
        return (given.hadAny, first, inFile)
    }
}
