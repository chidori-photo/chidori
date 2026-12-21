import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriImaging

private let ffmpegTool = "/opt/homebrew/bin/ffmpeg"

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

@Test func stillThumbnailFollowsSpecOrientationAndNeverUpscales() async throws {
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

    let large = try await generator.thumbnailJPEG(
        atPath: largeURL.path,
        kind: .photo,
        spec: .current
    )
    #expect(isJPEG(large))
    #expect(isBaselineJPEG(large))
    #expect(try jpegDimensions(large) == (512, 256))

    let small = try await generator.thumbnailJPEG(
        atPath: smallURL.path,
        kind: .photo,
        spec: .current
    )
    #expect(isJPEG(small))
    #expect(try jpegDimensions(small) == (7, 5))

    let rotated = try await generator.thumbnailJPEG(
        atPath: rotatedURL.path,
        kind: .photo,
        spec: .current
    )
    #expect(isJPEG(rotated))
    #expect(try jpegDimensions(rotated) == (256, 512))
}

@Test func corruptMissingAndUnsupportedInputsFailWithTypedErrors() async throws {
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

    await expectThumbnailError(.unsupported) {
        try await generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.jpg",
            kind: .unsupported,
            spec: .current
        )
    }
    await expectThumbnailError(.unreadable) {
        try await generator.thumbnailJPEG(
            atPath: corruptURL.path,
            kind: .photo,
            spec: .current
        )
    }
    await expectThumbnailError(.unreadable) {
        try await generator.thumbnailJPEG(
            atPath: directory.appendingPathComponent("missing.jpg").path,
            kind: .photo,
            spec: .current
        )
    }
    await expectThumbnailError(.toolUnavailable) {
        try await generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.mkv",
            kind: .video,
            spec: .current
        )
    }

    // Cancel inside the task before entering the generator so the
    // pre-start cancellation check is deterministic.
    let task = Task {
        withUnsafeCurrentTask { current in
            current?.cancel()
        }
        return try await generator.thumbnailJPEG(
            atPath: corruptURL.path,
            kind: .photo,
            spec: .current
        )
    }
    do {
        _ = try await task.value
        Issue.record("expected cancellation")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
}

private func waitForSignal(_ semaphore: DispatchSemaphore, timeout: TimeInterval = 5) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
}

@Test func stillThumbnailCancellationDuringSynchronousWorkIsObserved() async throws {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let generator = ChidoriImageDecoder(
        stillThumbnailRender: { _, _ in
            started.signal()
            release.wait()
            return try writeStillToData(width: 7, height: 5)
        }
    )
    let task = Task {
        try await generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.jpg",
            kind: .photo,
            spec: .current
        )
    }
    #expect(waitForSignal(started))
    task.cancel()
    release.signal()
    do {
        _ = try await task.value
        Issue.record("expected cancellation after synchronous work")
    } catch is CancellationError {
    } catch {
        Issue.record("expected CancellationError, got \(error)")
    }
}

private func writeStillToData(width: Int, height: Int) throws -> Data {
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let image = context.makeImage() else {
        throw FixtureError.setup
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw FixtureError.destination
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw FixtureError.finalize
    }
    return data as Data
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: ffmpegTool), "ffmpeg is not installed"))
func videoThumbnailIsGeneratedAtSpecAndNeverUpscaled() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-video-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let smallURL = directory.appendingPathComponent("small.mp4")
    let largeURL = directory.appendingPathComponent("large.mp4")
    #expect(try runTool(ffmpegTool, [
        "-v", "error", "-y",
        "-f", "lavfi", "-i", "testsrc=size=64x48:rate=5:duration=0.2",
        "-c:v", "mpeg4", smallURL.path,
    ]) == 0)
    #expect(try runTool(ffmpegTool, [
        "-v", "error", "-y",
        "-f", "lavfi", "-i", "testsrc=size=800x400:rate=5:duration=0.2",
        "-c:v", "mpeg4", largeURL.path,
    ]) == 0)
    let rotatedURL = directory.appendingPathComponent("rotated.mp4")
    #expect(try runTool(ffmpegTool, [
        "-v", "error", "-y",
        "-display_rotation", "90",
        "-i", largeURL.path,
        "-c", "copy",
        rotatedURL.path,
    ]) == 0)

    let generator = ChidoriImageDecoder(videoExecutablePath: "/nonexistent/ffprobe")
    let small = try await generator.thumbnailJPEG(
        atPath: smallURL.path,
        kind: .video,
        spec: .current
    )
    #expect(isJPEG(small))
    #expect(try jpegDimensions(small) == (64, 48))

    let large = try await generator.thumbnailJPEG(
        atPath: largeURL.path,
        kind: .video,
        spec: .current
    )
    #expect(isJPEG(large))
    #expect(isBaselineJPEG(large))
    #expect(try jpegDimensions(large) == (512, 256))

    let rotated = try await generator.thumbnailJPEG(
        atPath: rotatedURL.path,
        kind: .video,
        spec: .current
    )
    #expect(isJPEG(rotated))
    #expect(try jpegDimensions(rotated) == (256, 512))

    let corruptURL = directory.appendingPathComponent("corrupt.mkv")
    try Data([0x00, 0x01, 0x02, 0x03]).write(to: corruptURL)
    await expectThumbnailError(.unreadable) {
        try await generator.thumbnailJPEG(
            atPath: corruptURL.path,
            kind: .video,
            spec: .current
        )
    }
}
