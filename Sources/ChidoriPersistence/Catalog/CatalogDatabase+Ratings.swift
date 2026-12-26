import ChidoriDomain
import ChidoriServices

/// Ratings of photos and videos for `CatalogDatabase` (decision 0025).
extension CatalogDatabase {
    public func setMediaItemRatings(
        _ shown: [MediaItem], rating: Rating
    ) throws -> (items: [MediaItem], change: RatingChange) {
        // Not built yet.
        throw CatalogError.storageFailure
    }
}
