import Foundation
import ChidoriDomain
import ChidoriServices

/// Extracts one rotated video poster frame as JPEG with ffmpeg (decision 0011).
struct FFmpegVideoPosterGenerator: Sendable {
    let executablePath: String
    let timeoutSeconds: Double

    init(
        executablePath: String = "/opt/homebrew/bin/ffmpeg",
        timeoutSeconds: Double = 10
    ) {
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
    }

    func thumbnailJPEG(
        atPath path: String,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> ReadPicture {
        let maxPixel = spec.maxPixelSize
        // Bound each axis independently so small videos are never upscaled.
        let scale = "scale=w='min(\(maxPixel),iw)':h='min(\(maxPixel),ih)':force_original_aspect_ratio=decrease"
        let quality = max(2, min(31, Int(((1.0 - spec.jpegQuality) * 31).rounded())))
        // `ProcessRunner` caps captured stdout at 1 MiB. The current 512 px
        // spec stays far below that; a future larger spec whose frame exceeds
        // the cap fails with a typed `.unreadable` error instead of growing
        // memory without bound.
        let arguments = [
            "-v", "error",
            "-y",
            "-i", path,
            "-frames:v", "1",
            "-vf", scale,
            "-q:v", "\(quality)",
            "-f", "image2pipe",
            "-vcodec", "mjpeg",
            "pipe:1",
        ]
        let processCancellation = ProcessCancellation()
        cancellation.onCancel { processCancellation.cancel() }
        let output: ProcessOutput
        do {
            output = try ProcessRunner.runBlocking(
                executablePath: executablePath,
                arguments: arguments,
                timeoutSeconds: timeoutSeconds,
                cancellation: processCancellation
            )
        } catch let error as ProcessRunnerError {
            switch error {
            case .launchFailed:
                throw ImageDecodingError.toolUnavailable
            case .timedOut:
                throw ImageDecodingError.timedOut
            case .cancelled:
                throw CancellationError()
            case .outputTooLarge:
                throw ImageDecodingError.unreadable
            }
        }
        guard output.exitCode == 0,
              ImageIOThumbnailGenerator.isJPEG(output.stdout) else {
            throw ImageDecodingError.unreadable
        }
        // ffmpeg doesn't say which file it has opened.
        return ReadPicture(data: output.stdout, file: nil)
    }
}
