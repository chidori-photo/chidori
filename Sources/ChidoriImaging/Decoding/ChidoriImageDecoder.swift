import Foundation
import ChidoriDomain
import ChidoriServices

/// Production `ImageDecoder` combining ImageIO stills with ffprobe video metadata.
public struct ChidoriImageDecoder: ImageDecoder, ThumbnailGenerator, Sendable {
    private let photoReader = ImageIOPhotoMetadataReader()
    private let stillThumbnailGenerator = ImageIOThumbnailGenerator()
    private let videoReader: FFprobeVideoMetadataReader
    private let videoPosterGenerator: FFmpegVideoPosterGenerator

    /// `videoTimeZone` converts videos that recorded their capture time only in
    /// UTC to local clock time. It is the Mac's own time zone unless a test
    /// passes a fixed one.
    public init(
        videoExecutablePath: String = "/opt/homebrew/bin/ffprobe",
        videoTimeoutSeconds: Double = 60,
        videoTimeZone: TimeZone = .current,
        videoPosterExecutablePath: String = "/opt/homebrew/bin/ffmpeg",
        thumbnailTimeoutSeconds: Double = 10
    ) {
        self.videoReader = FFprobeVideoMetadataReader(
            executablePath: videoExecutablePath,
            timeoutSeconds: videoTimeoutSeconds,
            timeZone: videoTimeZone
        )
        self.videoPosterGenerator = FFmpegVideoPosterGenerator(
            executablePath: videoPosterExecutablePath,
            timeoutSeconds: thumbnailTimeoutSeconds
        )
    }

    public func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try photoReader.photoMetadata(atPath: path)
    }

    public func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        try videoReader.videoMetadata(atPath: path, cancellation: cancellation)
    }

    public func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        guard !cancellation.isCanceled else {
            throw CancellationError()
        }
        switch kind {
        case .unsupported:
            throw ImageDecodingError.unsupported
        case .photo:
            // ImageIO can't be stopped, so its result is dropped after a cancellation.
            return try stillThumbnailGenerator.thumbnailJPEG(atPath: path, spec: spec)
        case .video:
            return try videoPosterGenerator.thumbnailJPEG(
                atPath: path, spec: spec, cancellation: cancellation
            )
        }
    }
}
