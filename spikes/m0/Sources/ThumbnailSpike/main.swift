// Thumbnail and video extraction spike.
//
// Reads a manifest of real NAS files and measures the two generation paths
// proposed in decision 0011: ImageIO for stills and ffprobe/ffmpeg for videos.
// It only reads the source files and writes temporary poster JPEGs to the
// local temp directory; no NAS path is stored in the repository.
//
// Swift notes for readers new to the language:
// - `[CFString: Any]` dictionaries are bridged to CoreFoundation's
//   `CFDictionary` with `as CFDictionary` when calling ImageIO (C APIs).
// - `guard let` exits the current scope early unless an optional has a value.
// - `import Darwin` brings in POSIX C APIs such as `getrusage`.
import Darwin
import Foundation
import ImageIO
import M0Bench
import UniformTypeIdentifiers

private let stillExtensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "psd", "heic", "heif"]
private let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "mov", "webm"]
private let maxPixelSize = 512
private let jpegQuality = 0.8
private let ffmpegPath = "/opt/homebrew/bin/ffmpeg"
private let ffprobePath = "/opt/homebrew/bin/ffprobe"

private struct StillRun {
    let path: String
    let ext: String
    let thumbMs: Double
    let encodeMs: Double
    let outputBytes: Int
    let blockReadBytes: Int64
    let width: Int
    let height: Int
    let failed: Bool
}

private struct VideoRun {
    let path: String
    let metadataMs: Double
    let posterMs: Double
    let posterBytes: Int
    let metadataOK: Bool
    let posterOK: Bool
    let duration: Double?
}

private func nanoseconds(_ duration: Duration) -> UInt64 {
    let components = duration.components
    let total = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
    return UInt64(max(0, total))
}

private func ms(_ nanoseconds: UInt64) -> Double {
    Double(nanoseconds) / 1_000_000
}

/// `getrusage` reports accounting from the kernel. `ru_inblock` counts 512-byte
/// block input operations; on SMB this returned 0 in the spike, so the value
/// is recorded only as a best-effort diagnostic, not as bytes actually read.
private func blockBytes(_ usage: rusage) -> Int64 {
    Int64(usage.ru_inblock) * 512
}

private func selfBlockBytes() -> Int64 {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return blockBytes(usage)
}

private func childrenBlockBytes() -> Int64 {
    var usage = rusage()
    getrusage(RUSAGE_CHILDREN, &usage)
    return blockBytes(usage)
}

private func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
}

private func mean(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    return values.reduce(0, +) / Double(values.count)
}

/// Generates one JPEG thumbnail in memory and returns its timings and size.
/// The return type is an optional tuple: `nil` means ImageIO could not decode
/// or encode this file. `guard let` unwraps each C API result or returns nil.
///
/// `CGImageSource` is ImageIO's lazy reader; `CGImage` is a decoded bitmap;
/// `CGImageDestination` writes an encoded image into `NSMutableData`. The
/// CFDictionary option keys are documented constants; `kCGImageSourceCreateThumbnailFromImageIfAbsent`
/// lets ImageIO use an embedded preview instead of decoding the full image.
private func makeStillThumbnail(path: String) -> (thumbMs: Double, encodeMs: Double, bytes: Int, blockRead: Int64, width: Int, height: Int)? {
    let url = URL(fileURLWithPath: path)
    let beforeBlocks = selfBlockBytes()
    let clock = ContinuousClock()
    let start = clock.now
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
        return nil
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    let decodeDone = clock.now
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
        return nil
    }
    let destOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
    CGImageDestinationAddImage(destination, image, destOptions as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        return nil
    }
    let encodeDone = clock.now
    let afterBlocks = selfBlockBytes()
    return (
        ms(nanoseconds(start.duration(to: decodeDone))),
        ms(nanoseconds(decodeDone.duration(to: encodeDone))),
        data.length,
        max(0, afterBlocks - beforeBlocks),
        image.width,
        image.height
    )
}

/// Runs a child process without a shell (arguments are an array, so spaces and
/// special characters in paths are not interpreted). Both pipes are drained
/// before `waitUntilExit()` to avoid deadlock when a pipe buffer fills.
/// `do/catch` handles the throwing `process.run()` call; errors are returned
/// as exit code -1 instead of crashing the benchmark.
private func runProcess(_ executable: String, _ arguments: [String]) -> (exitCode: Int32, stdout: Data, stderr: Data) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    do {
        try process.run()
    } catch {
        return (-1, Data(), Data(error.localizedDescription.utf8))
    }
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, outData, errData)
}

/// Measures ffprobe metadata lookup and ffmpeg poster extraction for one video.
/// JSON output is parsed with `JSONSerialization` (Foundation's untyped JSON
/// API); `try?` converts a parsing throw into `nil`, and `if let ... as?`
/// casts the untyped dictionaries/strings to expected types safely.
private func runVideo(path: String, posterURL: URL) -> VideoRun {
    let clock = ContinuousClock()
    let metaStart = clock.now
    // Get metadata and read a small sample from SMB through ffprobe.
    let probe = runProcess(ffprobePath, [
        "-v", "error",
        "-select_streams", "v:0",
        "-show_entries", "stream=width,height,codec_name,duration:format=duration",
        "-of", "json",
        path,
    ])
    let metaMs = ms(nanoseconds(metaStart.duration(to: clock.now)))
    var duration: Double?
    if probe.exitCode == 0, let object = try? JSONSerialization.jsonObject(with: probe.stdout) as? [String: Any] {
        if let format = object["format"] as? [String: Any], let value = format["duration"] as? String {
            duration = Double(value)
        }
    }
    let beforeBlocks = childrenBlockBytes()
    let posterStart = clock.now
    let poster = runProcess(ffmpegPath, [
        "-v", "error",
        "-y",
        "-i", path,
        "-frames:v", "1",
        "-vf", "scale=512:512:force_original_aspect_ratio=decrease",
        "-q:v", "3",
        posterURL.path,
    ])
    let posterMs = ms(nanoseconds(posterStart.duration(to: clock.now)))
    let afterBlocks = childrenBlockBytes()
    let posterBytes = (try? FileManager.default.attributesOfItem(atPath: posterURL.path)[.size] as? NSNumber)?.intValue ?? 0
    _ = beforeBlocks
    _ = afterBlocks
    try? FileManager.default.removeItem(at: posterURL)
    return VideoRun(
        path: path,
        metadataMs: metaMs,
        posterMs: posterMs,
        posterBytes: posterBytes,
        metadataOK: probe.exitCode == 0,
        posterOK: poster.exitCode == 0 && posterBytes > 0,
        duration: duration
    )
}

/// Aggregates one pass of still-thumbnail runs. `Dictionary(grouping:by:)`
/// partitions an array into `[Key: [Element]]`; `map(\.thumbMs)` is shorthand
/// for `map { $0.thumbMs }` using a key path. `median` and `mean` are helpers above.
private func summarizeStill(_ label: String, _ runs: [StillRun]) {
    let good = runs.filter { !$0.failed }
    let byExt = Dictionary(grouping: good, by: { $0.ext })
    let overallLines = [
        "median thumb+encode ms: \(String(format: "%.2f", median(good.map { $0.thumbMs + $0.encodeMs })))",
        "mean thumb+encode ms: \(String(format: "%.2f", mean(good.map { $0.thumbMs + $0.encodeMs })))",
        "median decode ms: \(String(format: "%.2f", median(good.map(\.thumbMs))))",
        "median encode ms: \(String(format: "%.2f", median(good.map(\.encodeMs))))",
        "median output bytes: \(Int(median(good.map { Double($0.outputBytes) })))",
        "mean block-read bytes (ru_inblock): \(Int(mean(good.map { Double($0.blockReadBytes) })))",
        "failures: \(runs.count - good.count) of \(runs.count)",
    ]
    print("STILLS \(label): " + overallLines.joined(separator: ", "))
    for ext in byExt.keys.sorted() {
        let items = byExt[ext] ?? []
        let totalMs = items.map { $0.thumbMs + $0.encodeMs }
        print("  \(ext): n=\(items.count), median total=\(String(format: "%.1f", median(totalMs))) ms, mean total=\(String(format: "%.1f", mean(totalMs))) ms, median decode=\(String(format: "%.1f", median(items.map(\.thumbMs)))) ms, median encode=\(String(format: "%.1f", median(items.map(\.encodeMs)))) ms, median bytes=\(Int(median(items.map { Double($0.outputBytes) }))), median dims=\(Int(median(items.map { Double($0.width) })))x\(Int(median(items.map { Double($0.height) })))")
    }
}

/// Entry point. Args: `--manifest <path>` points at a tab-separated file of
/// `still<TAB>path` or `video<TAB>path` lines. `split(whereSeparator: \.isNewline)`
/// splits lines without allocating an extra array of all lines at once;
/// `maxSplits: 1` keeps any tabs inside the path. `guard ... else { continue }`
/// skips malformed lines. `try String(contentsOfFile:encoding:)` reads the
/// manifest and throws if it is missing.
@main
struct ThumbnailSpike {
    static func main() throws {
        let args = CommandLine.arguments
        let defaultManifest = FileManager.default.temporaryDirectory.appendingPathComponent("m0_media_manifest.tsv").path
        var manifestPath = defaultManifest
        if let index = args.firstIndex(of: "--manifest"), index + 1 < args.count {
            manifestPath = args[index + 1]
        }
        let manifest = try String(contentsOfFile: manifestPath, encoding: .utf8)
        var stills: [(String, String)] = []
        var videos: [(String, String)] = []
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let kind = parts[0]
            let path = parts[1]
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if kind == "still" || stillExtensions.contains(ext) {
                stills.append((ext, path))
            } else if kind == "video" || videoExtensions.contains(ext) {
                videos.append((ext, path))
            }
        }
        print("chidori M0 thumbnail spike")
        print(EnvironmentInfo.current)
        print("manifest: \(manifestPath) (stills: \(stills.count), videos: \(videos.count))")
        print("thumbnail spec: JPEG quality \(jpegQuality), max \(maxPixelSize) px; video poster via ffmpeg; metadata via ffprobe")

        // Cold pass, then warm pass.
        let coldStart = ContinuousClock().now
        var coldRuns: [StillRun] = []
        for (ext, path) in stills {
            if let result = makeStillThumbnail(path: path) {
                coldRuns.append(StillRun(path: path, ext: ext, thumbMs: result.thumbMs, encodeMs: result.encodeMs, outputBytes: result.bytes, blockReadBytes: result.blockRead, width: result.width, height: result.height, failed: false))
            } else {
                coldRuns.append(StillRun(path: path, ext: ext, thumbMs: 0, encodeMs: 0, outputBytes: 0, blockReadBytes: 0, width: 0, height: 0, failed: true))
            }
        }
        let coldWall = ms(nanoseconds(coldStart.duration(to: ContinuousClock().now)))
        print(String(format: "STILLS cold pass wall: %.1f ms (%.2f ms/file)", coldWall, coldWall / Double(max(1, stills.count))))
        summarizeStill("cold", coldRuns)

        // Warm pass
        let warmStart = ContinuousClock().now
        var warmRuns: [StillRun] = []
        for (ext, path) in stills {
            if let result = makeStillThumbnail(path: path) {
                warmRuns.append(StillRun(path: path, ext: ext, thumbMs: result.thumbMs, encodeMs: result.encodeMs, outputBytes: result.bytes, blockReadBytes: result.blockRead, width: result.width, height: result.height, failed: false))
            } else {
                warmRuns.append(StillRun(path: path, ext: ext, thumbMs: 0, encodeMs: 0, outputBytes: 0, blockReadBytes: 0, width: 0, height: 0, failed: true))
            }
        }
        let warmWall = ms(nanoseconds(warmStart.duration(to: ContinuousClock().now)))
        print(String(format: "STILLS warm pass wall: %.1f ms (%.2f ms/file)", warmWall, warmWall / Double(max(1, stills.count))))
        summarizeStill("warm", warmRuns)

        // Video pass (cold then warm)
        let posterDir = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-m0-posters-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: posterDir, withIntermediateDirectories: true)
        func runVideoPass(_ label: String) -> [VideoRun] {
            let start = ContinuousClock().now
            var runs: [VideoRun] = []
            for (_, path) in videos {
                let posterURL = posterDir.appendingPathComponent(UUID().uuidString + ".jpg")
                runs.append(runVideo(path: path, posterURL: posterURL))
            }
            let wall = ms(nanoseconds(start.duration(to: ContinuousClock().now)))
            print(String(format: "VIDEOS %@ pass wall: %.1f ms (%.2f ms/file)", label, wall, wall / Double(max(1, videos.count))))
            return runs
        }
        let coldVideoRuns = runVideoPass("cold")
        let warmVideoRuns = runVideoPass("warm")
        for (label, runs) in [("cold", coldVideoRuns), ("warm", warmVideoRuns)] {
            let goodMeta = runs.filter(\.metadataOK).count
            let goodPoster = runs.filter(\.posterOK).count
            let metaMs = runs.filter(\.metadataOK).map(\.metadataMs)
            let posterMs = runs.filter(\.posterOK).map(\.posterMs)
            let sizes = runs.filter(\.posterOK).map { Double($0.posterBytes) }
            print("VIDEOS \(label): n=\(runs.count), metadata ok=\(goodMeta), poster ok=\(goodPoster), median metadata=\(String(format: "%.1f", median(metaMs))) ms, median poster=\(String(format: "%.1f", median(posterMs))) ms, mean poster=\(String(format: "%.1f", mean(posterMs))) ms, median poster bytes=\(Int(median(sizes)))")
        }
        try? FileManager.default.removeItem(at: posterDir)
    }
}
