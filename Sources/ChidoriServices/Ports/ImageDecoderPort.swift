import ChidoriDomain

/// Typed failures reading whitelisted technical metadata or previews.
public enum ImageDecodingError: Error, Equatable, Sendable {
    case unreadable
    case invalidMetadata
    case toolUnavailable
    case timedOut
    /// Unsupported media kinds have no thumbnail and render a generic tile.
    case unsupported
}

/// Port for technical metadata reading of stills and videos. Thumbnail
/// generation is the separate `ThumbnailGenerator` port.
///
/// Reads can block on a stalled NAS, so call them through `NASReader`.
/// Implementations never expose user metadata such as keywords, ratings, labels
/// or GPS (system invariant S2).
public protocol ImageDecoder: Sendable {
    /// Reads whitelisted technical metadata from a still image file.
    func photoMetadata(atPath path: String) throws -> PhotoMetadata
    /// Reads whitelisted technical metadata from a video container.
    ///
    /// Throws `CancellationError` without reading anything if `cancellation` was
    /// already canceled. Later, it ends the read at once. It never reports a
    /// canceled read as an `ImageDecodingError`, which would say that the video
    /// is damaged.
    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata
}
