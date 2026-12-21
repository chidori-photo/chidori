import Foundation
import ChidoriDomain

/// Port for producing thumbnail JPEG bytes for indexed photos and videos.
///
/// Adapters do blocking ImageIO or ffmpeg work off the main actor. Unsupported
/// media kinds never need a thumbnail and fail with
/// `ImageDecodingError.unsupported` without touching the filesystem.
public protocol ThumbnailGenerator: Sendable {
    /// Generates JPEG bytes for the media file at `path` matching `spec`.
    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data
}
