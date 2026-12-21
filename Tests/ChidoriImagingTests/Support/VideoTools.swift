import Foundation

/// The real `ffmpeg` and `ffprobe` executables the video adapter tests run.
enum VideoTools {
    static let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    static let ffprobe = "/opt/homebrew/bin/ffprobe"

    /// Whether tests that need the tools should run; pass it to `.enabled(if:)`.
    ///
    /// Without the tools those tests are skipped, so a machine without ffmpeg can
    /// still run the suite. CI sets `CHIDORI_REQUIRE_FFMPEG=1`, which runs them
    /// anyway: a missing tool then fails the test instead of hiding it.
    static var shouldRunTests: Bool {
        if ProcessInfo.processInfo.environment["CHIDORI_REQUIRE_FFMPEG"] == "1" { return true }
        return [ffmpeg, ffprobe].allSatisfy(FileManager.default.isExecutableFile(atPath:))
    }
}
