import Foundation

private let ffmpeg = "/opt/homebrew/bin/ffmpeg"

/// Whether tests that need ffmpeg and ffprobe should run; pass it to `.enabled(if:)`.
///
/// As in the tests of the video adapters: the merge check sets the variable, so that a missing
/// tool fails the test there instead of skipping it.
///
/// A closure, because Swift 6.4 refuses `AppBuildTests.swift` if a file of this module passes on a
/// method of `FileManager` itself.
let canMakeVideos = ProcessInfo.processInfo.environment["CHIDORI_REQUIRE_FFMPEG"] == "1"
    || [ffmpeg, "/opt/homebrew/bin/ffprobe"].allSatisfy { FileManager.default.isExecutableFile(atPath: $0) }

private struct FFmpegFailed: Error {
    let status: Int32
}

/// Makes a video with ffmpeg, without holding up a thread meanwhile.
func runFFmpeg(_ arguments: [String]) async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = ["-v", "error"] + arguments
    process.standardInput = FileHandle.nullDevice
    let status = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do { try process.run() } catch { continuation.resume(throwing: error) }
    }
    guard status == 0 else { throw FFmpegFailed(status: status) }
}
