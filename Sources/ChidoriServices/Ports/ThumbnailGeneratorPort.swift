import ChidoriDomain

/// Port for producing thumbnail JPEG bytes for indexed photos and videos.
///
/// It blocks its thread while it reads from the NAS, so call it through
/// `NASReader`. Unsupported media kinds never need a thumbnail and fail with
/// `ImageDecodingError.unsupported` without touching the filesystem.
public protocol ThumbnailGenerator: Sendable {
    /// Generates JPEG bytes for the media file at `path` matching `spec`, and says which file they are of.
    ///
    /// Throws `CancellationError` without reading anything if `cancellation` was
    /// already canceled. Later, it ends work that can be ended.
    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> ReadPicture
}
