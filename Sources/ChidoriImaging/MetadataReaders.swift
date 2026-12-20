// Stub entry points for metadata readers; implementation follows tests.

import Foundation
import ChidoriDomain
import ChidoriServices

enum ProcessRunnerError: Error, Equatable, Sendable {
    case launchFailed
    case timedOut
    case cancelled
}

struct ProcessOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

enum ProcessRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double
    ) async throws -> ProcessOutput {
        throw ProcessRunnerError.launchFailed
    }
}

struct ImageIOPhotoMetadataReader: Sendable {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        throw ImageDecodingError.unreadable
    }
}

struct FFprobeVideoMetadataReader: Sendable {
    let executablePath: String
    let timeoutSeconds: Double

    init(executablePath: String = "/opt/homebrew/bin/ffprobe", timeoutSeconds: Double = 10) {
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.toolUnavailable
    }

    static func parseVideoMetadata(from data: Data) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

public struct ChidoriImageDecoder: ImageDecoder, Sendable {
    private let photoReader = ImageIOPhotoMetadataReader()
    private let videoReader: FFprobeVideoMetadataReader

    public init(
        videoExecutablePath: String = "/opt/homebrew/bin/ffprobe",
        videoTimeoutSeconds: Double = 10
    ) {
        self.videoReader = FFprobeVideoMetadataReader(
            executablePath: videoExecutablePath,
            timeoutSeconds: videoTimeoutSeconds
        )
    }

    public func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        throw ImageDecodingError.unreadable
    }

    public func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.toolUnavailable
    }
}
