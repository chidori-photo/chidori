// Covers features/indexing/metadata-readers.feature. The rules for a video's
// capture date are in VideoCaptureDateTests.swift.
import CoreGraphics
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
    operation: () throws -> T
) {
    do {
        _ = try operation()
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

@Test func readsStillMetadataKeepingOnlyWhitelistedFields() throws {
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
    let metadata = try decoder.photoMetadata(atPath: url.path)
    #expect(metadata.width == 7)
    #expect(metadata.height == 5)
    #expect(metadata.orientation == .right)
    #expect(metadata.captureDate == (try expectedEpochMilliseconds("2024-05-06T07:08:09Z")))
}

@Test func stillWithoutEXIFHasNoCaptureDateOrOrientation() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-meta-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }

    try writeJPEG(to: url)
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    let metadata = try decoder.photoMetadata(atPath: url.path)
    #expect(metadata.width == 7)
    #expect(metadata.height == 5)
    #expect(metadata.orientation == nil)
    #expect(metadata.captureDate == nil)
}

@Test func corruptStillFailsWithUnreadableError() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-corrupt-\(UUID().uuidString).jpg")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: url)

    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    expectDecodingError(.unreadable) {
        try decoder.photoMetadata(atPath: url.path)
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

@Test func ffprobeRejectsMalformedAndInvalidMetadata() {
    expectDecodingError(.unreadable) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data("not json".utf8), timeZone: .gmt)
    }
    let invalidDuration = """
    {"streams":[{"width":10,"height":10,"codec_name":"h264","duration":"-1"}],"format":{}}
    """
    expectDecodingError(.invalidMetadata) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(invalidDuration.utf8), timeZone: .gmt)
    }
    let invalidCodec = """
    {"streams":[{"width":10,"height":10,"codec_name":" ","duration":"1"}],"format":{}}
    """
    expectDecodingError(.invalidMetadata) {
        try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(invalidCodec.utf8), timeZone: .gmt)
    }
}

@Test func ffprobeRejectsWrongTypesBooleansOverflowAndInvalidDates() {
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
        expectDecodingError(.invalidMetadata) {
            try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(payload.utf8), timeZone: .gmt)
        }
    }
}

@Test func ffprobeNonzeroExitMapsToUnreadable() {
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/bin/sh", videoTimeoutSeconds: 2)
    expectDecodingError(.unreadable) {
        try decoder.videoMetadata(atPath: "/tmp/not-needed.mkv", cancellation: ReadCancellation())
    }
}

@Test func missingFFprobeReportsToolUnavailable() {
    let decoder = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe", videoTimeoutSeconds: 1)
    expectDecodingError(.toolUnavailable) {
        try decoder.videoMetadata(atPath: "/tmp/not-needed.mkv", cancellation: ReadCancellation())
    }
}

/// Neither may look like a damaged video. An index job stops at the first, and
/// goes on after the second, which only concerns this file.
@Test func probeThatCannotStartOrFinishIsNotAnUnreadableVideo() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let probe = directory.appendingPathComponent("probe")
    try Data("#!/bin/sh\necho '{}'\nexec sleep 60\n".utf8).write(to: probe)

    expectDecodingError(.toolUnavailable) {
        try ChidoriImageDecoder(videoExecutablePath: probe.path)
            .videoMetadata(atPath: "video.mov", cancellation: ReadCancellation())
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
    expectDecodingError(.timedOut) {
        try ChidoriImageDecoder(videoExecutablePath: probe.path, videoTimeoutSeconds: 0.5)
            .videoMetadata(atPath: "video.mov", cancellation: ReadCancellation())
    }
}

/// The probe is a script that stands for ffprobe while it waits for a slow NAS.
/// It never ends by itself.
@Test func cancelingAVideoReadEndsItsProcess() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-probe-cancel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let started = directory.appendingPathComponent("started")
    let probe = directory.appendingPathComponent("probe")
    // Renaming makes the process ID appear all at once.
    let script = """
        #!/bin/sh
        echo $$ > '\(started.path).new'
        mv '\(started.path).new' '\(started.path)'
        exec tail -f /dev/null
        """
    try Data(script.utf8).write(to: probe)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
    // The limits only end a failing test.
    let decoder = ChidoriImageDecoder(videoExecutablePath: probe.path, videoTimeoutSeconds: 40)
    let cancellation = ReadCancellation()

    // The call blocks its thread, so another task cancels it.
    let canceling = Task {
        let deadline = ContinuousClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: started.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        cancellation.cancel()
    }
    // Without the cancellation it would fail with `timedOut`.
    #expect(throws: CancellationError.self) {
        try decoder.videoMetadata(atPath: "video.mov", cancellation: cancellation)
    }
    try await canceling.value

    let text = try String(contentsOf: started, encoding: .utf8)
    let process = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    // Signal 0 only asks whether the process is there.
    #expect(kill(process, 0) == -1)
    #expect(errno == ESRCH)
}

@Test func videoReadCanceledBeforeItsStartStartsNoProcess() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-probe-canceled-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let started = directory.appendingPathComponent("started")
    let probe = directory.appendingPathComponent("probe")
    try Data("#!/bin/sh\ntouch '\(started.path)'\necho '{}'\n".utf8).write(to: probe)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
    let cancellation = ReadCancellation()
    cancellation.cancel()

    #expect(throws: CancellationError.self) {
        try ChidoriImageDecoder(videoExecutablePath: probe.path)
            .videoMetadata(atPath: "video.mov", cancellation: cancellation)
    }
    #expect(!FileManager.default.fileExists(atPath: started.path))
}

@Test(.enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"))
func ffprobeReadsGeneratedVideoMetadata() throws {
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
    let metadata = try decoder.videoMetadata(atPath: url.path, cancellation: ReadCancellation())
    #expect(metadata.width == 64)
    #expect(metadata.height == 48)
    #expect(metadata.codec == "mpeg4")
    let duration = try #require(metadata.durationMilliseconds)
    #expect(duration > 0)
}

/// Phones store an upright video lying on its side, with a note to turn it.
@Test(
    .enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"),
    arguments: ["mp4", "mkv"], [(90, 48, 64), (-90, 48, 64), (180, 64, 48)])
func turnedVideoHasItsSizeUpright(container: String, turn: (degrees: Int, width: Int, height: Int)) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-turned-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let lying = directory.appendingPathComponent("lying.mp4").path
    let turned = directory.appendingPathComponent("turned.\(container)").path
    try #require(try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-f", "lavfi",
        "-i", "testsrc=size=64x48:rate=10:duration=0.5",
        "-c:v", "mpeg4",
        lying,
    ]) == 0)
    try #require(try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-display_rotation", "\(turn.degrees)",
        "-i", lying,
        "-c", "copy",
        turned,
    ]) == 0)

    let decoder = ChidoriImageDecoder(videoExecutablePath: VideoTools.ffprobe, videoTimeoutSeconds: 5)
    let metadata = try decoder.videoMetadata(atPath: turned, cancellation: ReadCancellation())
    #expect(metadata.width == turn.width)
    #expect(metadata.height == turn.height)
}

/// What ffprobe says beside the size, and whether the video is turned on its side by it.
@Test(arguments: [
    (#""side_data_list":[{"rotation":90}]"#, true),
    (#""side_data_list":[{"rotation":-90}]"#, true),
    (#""side_data_list":[{"rotation":270}]"#, true),
    (#""side_data_list":[{"rotation":-270}]"#, true),
    (#""side_data_list":[{"rotation":89}]"#, true),
    (#""side_data_list":[{"rotation":-89}]"#, true),
    (#""side_data_list":[{"rotation":88}]"#, false),
    // The other side data of the stream are there too, but empty.
    (#""side_data_list":[{},{"rotation":-90}]"#, true),
    (#""side_data_list":[{"rotation":0}]"#, false),
    (#""side_data_list":[{"rotation":180}]"#, false),
    (#""side_data_list":[{"rotation":-180}]"#, false),
    (#""side_data_list":[{"rotation":360}]"#, false),
    (#""side_data_list":[{"rotation":45}]"#, false),
    (#""side_data_list":[]"#, false),
    (#""side_data_list":[{}]"#, false),
    // A note that can't be read doesn't cost the video its other details.
    (#""side_data_list":[{"rotation":"sideways"}]"#, false),
    (#""side_data_list":[{"rotation":null}]"#, false),
    (#""side_data_list":7"#, false),
    (#""codec_name":"h264""#, false),
])
func onlyAQuarterTurnSwapsWidthAndHeight(sideData: String, isOnItsSide: Bool) throws {
    let json = #"{"streams":[{"width":1920,"height":1080,\#(sideData)}],"format":{}}"#
    let metadata = try FFprobeVideoMetadataReader.parseVideoMetadata(from: Data(json.utf8), timeZone: .gmt)
    #expect(metadata.width == (isOnItsSide ? 1080 : 1920))
    #expect(metadata.height == (isOnItsSide ? 1920 : 1080))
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
    let expected = try #require(try decoder(in: "Asia/Tokyo").photoMetadata(atPath: photo.path).captureDate)
    // The Mac's time zone must not matter when the video has its own local time.
    #expect(try decoder(in: "America/New_York").videoMetadata(atPath: local, cancellation: ReadCancellation()).captureDate == expected)
    #expect(try decoder(in: "Asia/Tokyo").videoMetadata(atPath: utc, cancellation: ReadCancellation()).captureDate == expected)
}
