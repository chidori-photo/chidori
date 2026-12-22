// Covers features/indexing/metadata-readers.feature. The rules for a video's
// capture date are in VideoCaptureDateTests.swift.
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriImaging

private enum FixtureError: Error {
    case setup
    case destination
    case finalize
}

private func writeJPEG(to url: URL, properties: [CFString: Any] = [:]) throws {
    let width = 7
    let height = 5
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw FixtureError.setup
    }
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw FixtureError.setup
    }
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw FixtureError.destination
    }
    CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw FixtureError.finalize
    }
}

private func expectedEpochMilliseconds(_ iso8601: String) throws -> Int64 {
    let formatter = ISO8601DateFormatter()
    let date = try #require(formatter.date(from: iso8601))
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

private func expectDecodingError<T>(
    _ expected: ImageDecodingError,
    operation: () async throws -> T
) async {
    do {
        _ = try await operation()
        Issue.record("expected \(expected), but operation succeeded")
    } catch let error as ImageDecodingError {
        #expect(error == expected)
    } catch {
        Issue.record("expected \(expected), got \(error)")
    }
}

private func runTool(_ path: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    _ = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus
}

@Test func readsStillMetadataKeepingOnlyWhitelistedFields() async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-meta-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }

    let properties: [CFString: Any] = [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09",
        ],
    ]
    try writeJPEG(to: url, properties: properties)

    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    let metadata = try await decoder.photoMetadata(atPath: url.path)
    #expect(metadata.width == 7)
    #expect(metadata.height == 5)
    #expect(metadata.orientation == .right)
    #expect(metadata.captureDate == (try expectedEpochMilliseconds("2024-05-06T07:08:09Z")))
}

@Test func stillWithoutEXIFHasNoCaptureDateOrOrientation() async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-meta-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }

    try writeJPEG(to: url)
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    let metadata = try await decoder.photoMetadata(atPath: url.path)
    #expect(metadata.width == 7)
    #expect(metadata.height == 5)
    #expect(metadata.orientation == nil)
    #expect(metadata.captureDate == nil)
}

@Test func corruptStillFailsWithUnreadableError() async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-corrupt-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: url)

    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    await expectDecodingError(.unreadable) {
        try await decoder.photoMetadata(atPath: url.path)
    }
}

@Test func ffprobeParsesJSONMetadata() throws {
    let json = """
    {
      "streams": [
        {
          "width": 1920,
          "height": 1080,
          "codec_name": "h264",
          "duration": "12.345"
        }
      ],
      "format": {
        "duration": "12.345",
        "tags": {
          "creation_time": "2024-05-06T07:08:09.000000Z"
        }
      }
    }
    """
    let metadata = try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(json.utf8), timeZone: .gmt)
    #expect(metadata.width == 1920)
    #expect(metadata.height == 1080)
    #expect(metadata.codec == "h264")
    #expect(metadata.durationMilliseconds == 12345)
    #expect(metadata.captureDate == (try expectedEpochMilliseconds("2024-05-06T07:08:09Z")))
}

@Test func ffprobeParsesStreamTagCreationTimeAndDurationFallback() throws {
    let json = """
    {
      "streams": [
        {
          "width": 640,
          "height": 480,
          "codec_name": "vp9",
          "duration": "2.5",
          "tags": {
            "creation_time": "2025-01-02T03:04:05Z"
          }
        }
      ],
      "format": {}
    }
    """
    let metadata = try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(json.utf8), timeZone: .gmt)
    #expect(metadata.width == 640)
    #expect(metadata.height == 480)
    #expect(metadata.codec == "vp9")
    #expect(metadata.durationMilliseconds == 2500)
    #expect(metadata.captureDate == (try expectedEpochMilliseconds("2025-01-02T03:04:05Z")))
}

@Test func ffprobeRejectsMalformedAndInvalidMetadata() async {
    await expectDecodingError(.unreadable) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data("not json".utf8), timeZone: .gmt)
    }
    let invalidDuration = """
    {"streams":[{"width":10,"height":10,"codec_name":"h264","duration":"-1"}],"format":{}}
    """
    await expectDecodingError(.invalidMetadata) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(invalidDuration.utf8), timeZone: .gmt)
    }
    let invalidCodec = """
    {"streams":[{"width":10,"height":10,"codec_name":" ","duration":"1"}],"format":{}}
    """
    await expectDecodingError(.invalidMetadata) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(invalidCodec.utf8), timeZone: .gmt)
    }
}

@Test func ffprobeRejectsWrongTypesBooleansOverflowAndInvalidDates() async {
    let badPayloads = [
        #"{"streams":"oops","format":1}"#,
        #"{"streams":[1],"format":{}}"#,
        #"{"streams":[{"width":true,"height":10,"codec_name":"h264"}],"format":{}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264","duration":true}],"format":{}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":7}],"format":{}}"#,
        #"{"streams":[{"width":9223372036854775808,"height":10,"codec_name":"h264"}],"format":{}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"duration":false}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"tags":"oops"}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"tags":{"creation_time":7}}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"tags":{"creation_time":"2024-02-30T07:08:09Z"}}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"tags":{"creation_time":"  2024-05-06T07:08:09Z"}}}"#,
        #"{"streams":[{"width":10,"height":10,"codec_name":"h264"}],"format":{"tags":{"creation_time":"2024-05-06T07:08:09"}}}"#,
    ]

    for payload in badPayloads {
        await expectDecodingError(.invalidMetadata) {
            try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(payload.utf8), timeZone: .gmt)
        }
    }
}

@Test func ffprobeNonzeroExitMapsToUnreadable() async {
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/bin/sh", videoTimeoutSeconds: 2)
    await expectDecodingError(.unreadable) {
        try await decoder.videoMetadata(atPath: "/tmp/not-needed.mkv")
    }
}

@Test func missingFFprobeReportsToolUnavailable() async {
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe", videoTimeoutSeconds: 1)
    await expectDecodingError(.toolUnavailable) {
        try await decoder.videoMetadata(atPath: "/tmp/not-needed.mkv")
    }
}

@Test func processRunnerTimesOutAndTerminatesChild() async {
    do {
        _ = try await ProcessRunner.run(
            executablePath: "/bin/sleep",
            arguments: ["5"],
            timeoutSeconds: 0.1
        )
        Issue.record("expected timeout")
    } catch let error as ProcessRunnerError {
        #expect(error == .timedOut)
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

@Test func processRunnerReportsMissingExecutable() async {
    do {
        _ = try await ProcessRunner.run(
            executablePath: "/nonexistent/executable",
            arguments: [],
            timeoutSeconds: 1
        )
        Issue.record("expected launch failure")
    } catch let error as ProcessRunnerError {
        #expect(error == .launchFailed)
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

private func expectProcessCancelled<T: Sendable>(_ task: Task<T, Error>) async {
    do {
        _ = try await task.value
        Issue.record("expected cancellation")
    } catch is CancellationError {
    } catch let error as ProcessRunnerError {
        #expect(error == .cancelled)
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

@Test func processRunnerCancellationNeverCrashes() async {
    let immediate = Task {
        try await ProcessRunner.run(
            executablePath: "/bin/sleep",
            arguments: ["5"],
            timeoutSeconds: 1
        )
    }
    immediate.cancel()
    await expectProcessCancelled(immediate)

    let running = Task {
        try await ProcessRunner.run(
            executablePath: "/bin/sleep",
            arguments: ["5"],
            timeoutSeconds: 5
        )
    }
    try? await Task.sleep(nanoseconds: 50_000_000)
    running.cancel()
    await expectProcessCancelled(running)
}

@Test func processRunnerTimeoutKillsChildThatIgnoresTerminate() async throws {
    let pidURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-pid-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: pidURL) }
    let command = "echo $$ > '\(pidURL.path)'; trap '' TERM; exec sleep 30"

    do {
        _ = try await ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", command],
            timeoutSeconds: 0.2
        )
        Issue.record("expected timeout")
    } catch let error as ProcessRunnerError {
        #expect(error == .timedOut)
    } catch {
        Issue.record("unexpected error \(error)")
    }

    let pidText = try String(contentsOf: pidURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let pid = try #require(Int32(pidText))
    #expect(pid > 0)
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(Darwin.kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func processRunnerRejectsUnboundedOutput() async {
    do {
        _ = try await ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "head -c 2000000 /dev/zero"],
            timeoutSeconds: 5
        )
        Issue.record("expected outputTooLarge")
    } catch let error as ProcessRunnerError {
        #expect(error == .outputTooLarge)
    } catch {
        Issue.record("unexpected error \(error)")
    }
}

@Test(.enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"))
func ffprobeReadsGeneratedVideoMetadata() async throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-video-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }

    let status = try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-f", "lavfi",
        "-i", "testsrc=size=64x48:rate=10:duration=0.5",
        "-c:v", "mpeg4",
        url.path,
    ])
    #expect(status == 0)

    let decoder = ChidoriImageDecoder(videoExecutablePath: VideoTools.ffprobe, videoTimeoutSeconds: 5)
    let metadata = try await decoder.videoMetadata(atPath: url.path)
    #expect(metadata.width == 64)
    #expect(metadata.height == 48)
    #expect(metadata.codec == "mpeg4")
    let duration = try #require(metadata.durationMilliseconds)
    #expect(duration > 0)
}

@Test(.enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"), arguments: ["mov", "mkv"])
func photoAndVideoFilesOfTheSameMomentGetTheSameCaptureDate(container: String) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-moment-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    func makeVideo(_ name: String, tag: String, options: [String] = []) throws -> String {
        let path = directory.appendingPathComponent("\(name).\(container)").path
        let status = try runTool(VideoTools.ffmpeg, [
            "-v", "error", "-y",
            "-f", "lavfi",
            "-i", "testsrc=size=64x48:rate=10:duration=0.5",
            "-c:v", "mpeg4",
            "-metadata", tag,
        ] + options + [path])
        try #require(status == 0)
        return path
    }
    let photo = directory.appendingPathComponent("photo.jpg")
    try writeJPEG(to: photo, properties: [
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2024:07:01 19:00:00",
        ],
    ])
    // The same moment, recorded as Tokyo's clock time and as UTC. ffmpeg writes
    // the Apple tag to a MOV file only with `use_metadata_tags`, and to a
    // Matroska file with its name in capitals.
    let local = try makeVideo(
        "local",
        tag: "com.apple.quicktime.creationdate=2024-07-01T19:00:00+0900",
        options: ["-movflags", "use_metadata_tags"]
    )
    let utc = try makeVideo("utc", tag: "creation_time=2024-07-01T10:00:00Z")

    func decoder(in zone: String) throws -> ChidoriImageDecoder {
        ChidoriImageDecoder(
            videoExecutablePath: VideoTools.ffprobe,
            videoTimeoutSeconds: 5,
            videoTimeZone: try #require(TimeZone(identifier: zone))
        )
    }
    let expected = try #require(try await decoder(in: "Asia/Tokyo").photoMetadata(atPath: photo.path).captureDate)
    // The Mac's time zone must not matter when the video has its own local time.
    #expect(try await decoder(in: "America/New_York").videoMetadata(atPath: local).captureDate == expected)
    #expect(try await decoder(in: "Asia/Tokyo").videoMetadata(atPath: utc).captureDate == expected)
}
