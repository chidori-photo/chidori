import Foundation
import ChidoriDomain
import ChidoriServices

/// Production `ImageDecoder` combining ImageIO stills with ffprobe video metadata.
public struct ChidoriImageDecoder: ImageDecoder, ThumbnailGenerator, Sendable {
    private let photoReader = ImageIOPhotoMetadataReader()
    private let videoReader: FFprobeVideoMetadataReader

    public init(
        videoExecutablePath: String = "/opt/homebrew/bin/ffprobe",
        videoTimeoutSeconds: Double = 10,
        videoPosterExecutablePath: String = "/opt/homebrew/bin/ffmpeg",
        thumbnailTimeoutSeconds: Double = 10
    ) {
        self.videoReader = FFprobeVideoMetadataReader(
            executablePath: videoExecutablePath,
            timeoutSeconds: videoTimeoutSeconds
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
        throw ImageDecodingError.unsupported
    }
}
