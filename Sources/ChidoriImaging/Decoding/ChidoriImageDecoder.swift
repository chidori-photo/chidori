import Foundation
import ChidoriDomain
import ChidoriServices

/// Production `ImageDecoder` combining ImageIO stills with ffprobe video metadata.
public struct ChidoriImageDecoder: ImageDecoder, ThumbnailGenerator, Sendable {
    private let photoReader = ImageIOPhotoMetadataReader()
    private let stillThumbnailGenerator: ImageIOThumbnailGenerator
    private let videoReader: FFprobeVideoMetadataReader
    private let videoPosterGenerator: FFmpegVideoPosterGenerator

    /// `videoTimeZone` converts videos that recorded their capture time only in
    /// UTC to local clock time. It is the Mac's own time zone unless a test
    /// passes a fixed one.
    public init(
        videoExecutablePath: String = "/opt/homebrew/bin/ffprobe",
        videoTimeoutSeconds: Double = 10,
        videoTimeZone: TimeZone = .current,
        videoPosterExecutablePath: String = "/opt/homebrew/bin/ffmpeg",
        thumbnailTimeoutSeconds: Double = 10
    ) {
        self.init(
            videoExecutablePath: videoExecutablePath,
            videoTimeoutSeconds: videoTimeoutSeconds,
            videoTimeZone: videoTimeZone,
            videoPosterExecutablePath: videoPosterExecutablePath,
            thumbnailTimeoutSeconds: thumbnailTimeoutSeconds,
            stillThumbnailGenerator: ImageIOThumbnailGenerator()
        )
    }

    /// Internal seam for deterministic cancellation tests; production uses ImageIO.
    init(
        videoExecutablePath: String = "/opt/homebrew/bin/ffprobe",
        videoTimeoutSeconds: Double = 10,
        videoPosterExecutablePath: String = "/opt/homebrew/bin/ffmpeg",
        thumbnailTimeoutSeconds: Double = 10,
        stillThumbnailRender: @escaping @Sendable (String, ThumbnailSpec) throws -> Data
    ) {
        self.init(
            videoExecutablePath: videoExecutablePath,
            videoTimeoutSeconds: videoTimeoutSeconds,
            videoTimeZone: .current,
            videoPosterExecutablePath: videoPosterExecutablePath,
            thumbnailTimeoutSeconds: thumbnailTimeoutSeconds,
            stillThumbnailGenerator: ImageIOThumbnailGenerator(render: stillThumbnailRender)
        )
    }

    private init(
        videoExecutablePath: String,
        videoTimeoutSeconds: Double,
        videoTimeZone: TimeZone,
        videoPosterExecutablePath: String,
        thumbnailTimeoutSeconds: Double,
        stillThumbnailGenerator: ImageIOThumbnailGenerator
    ) {
        self.stillThumbnailGenerator = stillThumbnailGenerator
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

    public func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try Task.checkCancellation()
        return try photoReader.photoMetadata(atPath: path)
    }

    public func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        try await videoReader.videoMetadata(atPath: path)
    }

    public func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        try Task.checkCancellation()
        switch kind {
        case .unsupported:
            throw ImageDecodingError.unsupported
        case .photo:
            let generator = stillThumbnailGenerator
            // ImageIO is synchronous and cannot stop mid-call. Run it in a
            // detached task, forward cancellation to that task, and re-check
            // cancellation after the result returns so a cancelled caller
            // never receives a thumbnail as success.
            let work = Task.detached(priority: .userInitiated) {
                try generator.thumbnailJPEG(atPath: path, spec: spec)
            }
            return try await withTaskCancellationHandler {
                let data = try await work.value
                try Task.checkCancellation()
                return data
            } onCancel: {
                work.cancel()
            }
        case .video:
            return try await videoPosterGenerator.thumbnailJPEG(atPath: path, spec: spec)
        }
    }
}
