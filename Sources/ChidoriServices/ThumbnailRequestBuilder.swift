import Foundation
import ChidoriDomain

/// Builds a thumbnail request from a cataloged media item and its mounted volume.
public struct ThumbnailRequestBuilder: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver

    public init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver
    ) {
        self.store = store
        self.mountResolver = mountResolver
    }

    public func makeRequest(for item: MediaItem) throws -> ThumbnailRequest {
        throw ThumbnailServiceError.volumeUnavailable
    }
}
