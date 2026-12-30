import GRDB
import ChidoriDomain
import ChidoriServices

/// Ratings of photos and videos for `CatalogDatabase` (decision 0025).
extension CatalogDatabase {
    /// `CROSS JOIN` makes SQLite look up each item by its ID instead of going through all.
    public func ratings(ofItems itemIDs: Set<Int64>) throws -> Set<Rating> {
        let stored = try readCatalog { db in
            try Int.fetchAll(db, sql: """
                SELECT DISTINCT items.rating FROM json_each(?) AS selected
                CROSS JOIN media_items AS items ON items.id = selected.value
                WHERE items.rating <> 0 OR items.kind <> 'unsupported'
                """, arguments: [Self.json(Array(itemIDs))])
        }
        return Set(try stored.map {
            guard let rating = Rating(stored: $0) else { throw CatalogError.invalidStoredData }
            return rating
        })
    }

    public func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        guard !shown.isEmpty else {
            return ([], RatingChange(photos: [], matchCount: 0))
        }
        return try writeCatalog { db in
            // As they are now, because the window can be behind.
            let items = try Self.fetchItemsStillInPlace(db, shown)
            // The item says whether it can get a rating; nil means it cannot and is left out.
            let reached = items.compactMap { item in item.withRating(rating).map { (item, $0) } }
            let changed = reached.filter { $0.0.rating != rating }
            let photos = changed.map {
                RatingChange.Photo(
                    itemID: $0.0.id, fileSize: $0.0.fileSize, modifiedAt: $0.0.modifiedAt,
                    before: $0.0.rating, after: rating
                )
            }
            try Self.saveRatings(db, photos)
            noteGiven(to: changed.map(\.0), rating: rating)
            noteWork(db, photos.count)
            let updated = Dictionary(uniqueKeysWithValues: reached.map { ($0.0.id, $0.1) })
            return (
                items.map { updated[$0.id] ?? $0 },
                RatingChange(
                    photos: photos, matchCount: matchCount, leftOutCount: items.count - reached.count,
                    otherCount: changed.count { !$0.0.canGetRating })
            )
        }
    }

    /// Gives each photo the rating that it has after the change.
    static func saveRatings(_ db: Database, _ photos: [RatingChange.Photo]) throws {
        // SQLite reads the SQL only once for all of them.
        let update = try db.makeStatement(sql: "UPDATE media_items SET rating = ? WHERE id = ?")
        for photo in photos {
            try update.execute(arguments: [photo.after.stored, photo.itemID])
        }
    }
}

/// The number in the catalog. Nothing else turns one into a rating or back.
extension Rating {
    init?(stored: Int) {
        switch stored {
        case -1: self = .rejected
        case 0: self = .unrated
        default:
            guard let stars = Stars(rawValue: stored) else { return nil }
            self = .stars(stars)
        }
    }

    var stored: Int {
        switch self {
        case .rejected: -1
        case .unrated: 0
        case .stars(let stars): stars.rawValue
        }
    }
}
