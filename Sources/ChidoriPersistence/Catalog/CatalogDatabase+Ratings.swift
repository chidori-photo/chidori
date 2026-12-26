import GRDB
import ChidoriDomain
import ChidoriServices

/// Ratings of photos and videos for `CatalogDatabase` (decision 0025).
extension CatalogDatabase {
    public func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        guard !shown.isEmpty else {
            return ([], RatingChange(photos: []))
        }
        do {
            return try dbQueue.write { db in
                // As they are now, because the window can be behind.
                let items = try Self.fetchItemsStillInPlace(db, shown)
                let reached = rating == .unrated ? items : items.filter(\.canGetRating)
                let changed = reached.filter { $0.rating != rating }
                let photos = changed.map {
                    RatingChange.Photo(
                        itemID: $0.id, fileSize: $0.fileSize, modifiedAt: $0.modifiedAt,
                        before: $0.rating, after: rating
                    )
                }
                try Self.saveRatings(db, photos)
                noteGiven(to: changed, rating: rating)
                let reachedIDs = Set(reached.map(\.id))
                return (
                    items.map { reachedIDs.contains($0.id) ? $0.withRating(rating) : $0 },
                    RatingChange(
                        photos: photos, matchCount: matchCount, leftOutCount: items.count - reached.count,
                        otherCount: changed.count { !$0.canGetRating })
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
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
