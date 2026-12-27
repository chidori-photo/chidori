import ChidoriDomain
import ChidoriServices

/// Where thumbnails come from: the cache or, if it doesn't have one, the photo on the NAS.
///
/// Functions instead of the services themselves, so that a test can answer in their place.
/// `ThumbnailsInMemory` calls those marked `@MainActor` from there, so they go to their
/// service at once.
struct ThumbnailSource {
    /// Looks only into the cache.
    var cached: @MainActor (MediaItem) async throws -> ThumbnailResult?
    /// Finds out where the photo is, which waits for the NAS to tell where it is mounted. Not on
    /// the main thread, because it also asks the catalog.
    var makeRequest: @Sendable (MediaItem) async throws -> ThumbnailRequest
    /// Makes the thumbnail.
    var load: @MainActor (ThumbnailRequest, CurrentThumbnailPriority) async throws -> ThumbnailResult
    /// Decodes it. A damaged one from the cache is made again, with the request that the last
    /// function returns.
    var decode: @MainActor (
        ThumbnailResult, CurrentThumbnailPriority, @escaping @Sendable () async throws -> ThumbnailRequest
    ) async throws -> LargePhoto
}

extension ThumbnailSource {
    init(_ environment: AppEnvironment) {
        let service = environment.thumbnailService
        let builder = environment.thumbnailRequestBuilder
        let decoding = environment.thumbnailDecoding
        self.init(
            cached: { try await service.cachedThumbnail(for: $0) },
            makeRequest: { try await builder.makeRequest(for: $0) },
            load: { try await service.requestThumbnail(for: $0, priority: $1) },
            decode: { try await decoding.photo(of: $0, priority: $1, from: service, makingAgainWith: $2) })
    }
}
