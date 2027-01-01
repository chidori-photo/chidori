import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriImaging

private enum FixtureError: Error {
    case setup
    case destination
    case finalize
}

private func writeStill(
    to url: URL,
    width: Int,
    height: Int,
    properties: [CFString: Any] = [:]
) throws {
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
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(
              url as CFURL,
              UTType.jpeg.identifier as CFString,
              1,
              nil
          ) else {
        throw FixtureError.destination
    }
    CGImageDestinationAddImage(
        destination,
        image,
        properties.isEmpty ? nil : properties as CFDictionary
    )
    guard CGImageDestinationFinalize(destination) else {
        throw FixtureError.finalize
    }
}

private func jpegDimensions(_ data: Data) throws -> (width: Int, height: Int) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw FixtureError.setup
    }
    return (image.width, image.height)
}

private func isJPEG(_ data: Data) -> Bool {
    guard data.count >= 3 else { return false }
    return data[data.startIndex] == 0xFF
        && data[data.startIndex + 1] == 0xD8
        && data[data.startIndex + 2] == 0xFF
}

/// Walks JPEG marker segments to the first start-of-frame marker.
/// `FF C0` is baseline DCT, `FF C2` is progressive; the thumbnail spec
/// requires baseline JPEG.
private func isBaselineJPEG(_ data: Data) -> Bool {
    guard isJPEG(data) else { return false }
    var index = data.startIndex + 2
    let end = data.endIndex
    while index < end {
        guard data[index] == 0xFF else { return false }
        while index < end && data[index] == 0xFF {
            index += 1
        }
        guard index < end else { return false }
        let marker = data[index]
        index += 1
        if marker == 0xC0 { return true }
        if marker == 0xC2 || marker == 0xD9 || marker == 0xDA { return false }
        guard index + 2 <= end else { return false }
        let length = Int(data[index]) << 8 | Int(data[index + 1])
        guard length >= 2, index + length <= end else { return false }
        index += length
    }
    return false
}

private func expectThumbnailError<T>(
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

@Test func stillThumbnailFollowsSpecOrientationAndNeverUpscales() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let largeURL = directory.appendingPathComponent("large.jpg")
    try writeStill(to: largeURL, width: 700, height: 350)
    let smallURL = directory.appendingPathComponent("small.jpg")
    try writeStill(to: smallURL, width: 7, height: 5)
    let rotatedURL = directory.appendingPathComponent("rotated.jpg")
    try writeStill(to: rotatedURL, width: 700, height: 350, properties: [
        kCGImagePropertyOrientation: 6,
    ])

    let generator = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")

    let large = try generator.thumbnailJPEG(
        atPath: largeURL.path,
        kind: .photo,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(large))
    #expect(isBaselineJPEG(large))
    #expect(try jpegDimensions(large) == (512, 256))

    let small = try generator.thumbnailJPEG(
        atPath: smallURL.path,
        kind: .photo,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(small))
    #expect(try jpegDimensions(small) == (7, 5))

    let rotated = try generator.thumbnailJPEG(
        atPath: rotatedURL.path,
        kind: .photo,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(rotated))
    #expect(try jpegDimensions(rotated) == (256, 512))
}

@Test func corruptMissingAndUnsupportedInputsFailWithTypedErrors() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-errors-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let corruptURL = directory.appendingPathComponent("corrupt.jpg")
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: corruptURL)
    let generator = ChidoriImageDecoder(
        videoExecutablePath: "/nonexistent/ffprobe",
        videoPosterExecutablePath: "/nonexistent/ffmpeg"
    )

    expectThumbnailError(.unsupported) {
        try generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.jpg",
            kind: .unsupported,
            spec: .current,
            cancellation: ReadCancellation()
        )
    }
    // As Loupe view says about the same file: nothing in it looks like a photo.
    #expect(throws: LargePhotoError.unsupported) {
        try generator.thumbnailJPEG(
            atPath: corruptURL.path,
            kind: .photo,
            spec: .current,
            cancellation: ReadCancellation()
        )
    }
    expectThumbnailError(.unreadable) {
        try generator.thumbnailJPEG(
            atPath: directory.appendingPathComponent("missing.jpg").path,
            kind: .photo,
            spec: .current,
            cancellation: ReadCancellation()
        )
    }
    expectThumbnailError(.toolUnavailable) {
        try generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.mkv",
            kind: .video,
            spec: .current,
            cancellation: ReadCancellation()
        )
    }
}

@Test(.enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"))
func videoThumbnailIsGeneratedAtSpecAndNeverUpscaled() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-video-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let smallURL = directory.appendingPathComponent("small.mp4")
    let largeURL = directory.appendingPathComponent("large.mp4")
    #expect(try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5:duration=0.2",
        "-c:v", "mpeg4", smallURL.path,
    ]) == 0)
    #expect(try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-f", "lavfi", "-i", "testsrc=size=800x400:rate=5:duration=0.2",
        "-c:v", "mpeg4", largeURL.path,
    ]) == 0)
    let rotatedURL = directory.appendingPathComponent("rotated.mp4")
    #expect(try runTool(VideoTools.ffmpeg, [
        "-v", "error", "-y",
        "-display_rotation", "90",
        "-i", largeURL.path,
        "-c", "copy",
        rotatedURL.path,
    ]) == 0)

    let generator = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    let small = try generator.thumbnailJPEG(
        atPath: smallURL.path,
        kind: .video,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(small))
    #expect(try jpegDimensions(small) == (64, 48))

    let large = try generator.thumbnailJPEG(
        atPath: largeURL.path,
        kind: .video,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(large))
    #expect(isBaselineJPEG(large))
    #expect(try jpegDimensions(large) == (512, 256))

    let rotated = try generator.thumbnailJPEG(
        atPath: rotatedURL.path,
        kind: .video,
        spec: .current,
        cancellation: ReadCancellation()
    ).data
    #expect(isJPEG(rotated))
    #expect(try jpegDimensions(rotated) == (256, 512))

    let corruptURL = directory.appendingPathComponent("corrupt.mkv")
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: corruptURL)
    expectThumbnailError(.unreadable) {
        try generator.thumbnailJPEG(
            atPath: corruptURL.path,
            kind: .video,
            spec: .current,
            cancellation: ReadCancellation()
        )
    }
}

/// The tool is a script that stands for ffmpeg while it waits for a slow NAS.
@Test func cancelingAVideoThumbnailEndsItsProcess() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-cancel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let started = directory.appendingPathComponent("started")
    let tool = directory.appendingPathComponent("slow-tool")
    try Data("#!/bin/sh\ntouch '\(started.path)'\nexec sleep 60\n".utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    let generator = ChidoriImageDecoder(
        videoPosterExecutablePath: tool.path, thumbnailTimeoutSeconds: 50
    )
    let cancellation = ReadCancellation()

    // The call blocks its thread, so another task cancels it.
    let canceling = Task {
        let deadline = ContinuousClock.now + hangLimit
        while !FileManager.default.fileExists(atPath: started.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        cancellation.cancel()
    }
    // Without the cancellation it would fail with `timedOut`.
    #expect(throws: CancellationError.self) {
        try generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.mkv", kind: .video, spec: .current, cancellation: cancellation
        )
    }
    try await canceling.value
    #expect(FileManager.default.fileExists(atPath: started.path))
}
