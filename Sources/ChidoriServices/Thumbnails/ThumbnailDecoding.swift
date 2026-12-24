import Foundation
import ChidoriDomain

/// Decodes thumbnails away from the main thread.
public actor ThumbnailDecoding {
    private let decoder: any ThumbnailDecoder

    var waitingCount: Int { 0 }

    public init(decoder: any ThumbnailDecoder, maxDecodes: Int = 4) {
        self.decoder = decoder
    }

    public func photo(
        of result: ThumbnailResult,
        for request: ThumbnailRequest,
        priority: ThumbnailPriority,
        from service: ThumbnailService
    ) async throws -> LargePhoto {
        try await Task.detached { [decoder] in try decoder.decodeThumbnail(result.data) }.value
    }
}
