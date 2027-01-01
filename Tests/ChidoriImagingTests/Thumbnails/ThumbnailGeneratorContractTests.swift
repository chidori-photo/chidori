import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
@testable import ChidoriImaging

private enum ContractFixtureError: Error {
    case setup
    case destination
    case finalize
}

private func contractJPEG(width: Int, height: Int) throws -> Data {
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw ContractFixtureError.setup
    }
    context.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.3, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw ContractFixtureError.setup
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw ContractFixtureError.destination
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw ContractFixtureError.finalize
    }
    return data as Data
}

private func contractDimensions(_ data: Data) throws -> (width: Int, height: Int) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ContractFixtureError.setup
    }
    return (image.width, image.height)
}

private func contractJPEGDimensions(
    _ data: Data,
    spec: ThumbnailSpec
) throws -> (width: Int, height: Int) {
    guard data.count >= 3,
          data[data.startIndex] == 0xFF,
          data[data.startIndex + 1] == 0xD8,
          data[data.startIndex + 2] == 0xFF else {
        throw ContractFixtureError.setup
    }
    let dimensions = try contractDimensions(data)
    guard max(dimensions.width, dimensions.height) <= spec.maxPixelSize else {
        throw ContractFixtureError.setup
    }
    return dimensions
}

private struct FakeThumbnailSource: Sendable {
    let width: Int
    let height: Int
    /// Nil for a video.
    var file: PictureSource.SeenFile?
}

private struct FakeThumbnailGenerator: ThumbnailGenerator {
    let sources: [String: FakeThumbnailSource]

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> ReadPicture {
        guard !cancellation.isCanceled else {
            throw CancellationError()
        }
        if kind == .unsupported {
            throw ImageDecodingError.unsupported
        }
        guard let source = sources[path] else {
            throw ImageDecodingError.unreadable
        }
        // Mirror the real generators: honor the requested spec bound and
        // never upscale beyond the source dimensions.
        let scale = min(
            1.0,
            Double(spec.maxPixelSize) / Double(max(source.width, source.height))
        )
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
        return ReadPicture(data: try contractJPEG(width: width, height: height), file: source.file)
    }
}

private func expectContractError(
    _ expected: ImageDecodingError,
    _ operation: () throws -> ReadPicture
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

private func customSpec() throws -> ThumbnailSpec {
    try ThumbnailSpec(
        version: 7,
        format: .jpegBaseline,
        maxPixelSize: 128,
        jpegQuality: 0.6,
        rendererVersion: 2
    )
}

private func assertThumbnailGeneratorContract(
    _ generator: any ThumbnailGenerator,
    stillPath: String,
    stillFile: PictureSource.SeenFile,
    videoPath: String?,
    missingPath: String
) throws {
    let spec = try customSpec()
    let still = try generator.thumbnailJPEG(
        atPath: stillPath,
        kind: .photo,
        spec: spec,
        cancellation: ReadCancellation()
    )
    let stillDimensions = try contractJPEGDimensions(still.data, spec: spec)
    #expect(stillDimensions == (128, 64))
    #expect(still.file == stillFile)

    if let videoPath {
        let video = try generator.thumbnailJPEG(
            atPath: videoPath,
            kind: .video,
            spec: spec,
            cancellation: ReadCancellation()
        )
        let videoDimensions = try contractJPEGDimensions(video.data, spec: spec)
        #expect(videoDimensions == (128, 64))
        #expect(video.file == nil)
    }

    expectContractError(.unsupported) {
        try generator.thumbnailJPEG(
            atPath: "/tmp/not-needed.jpg",
            kind: .unsupported,
            spec: spec,
            cancellation: ReadCancellation()
        )
    }
    expectContractError(.unreadable) {
        try generator.thumbnailJPEG(
            atPath: missingPath,
            kind: .photo,
            spec: spec,
            cancellation: ReadCancellation()
        )
    }

    let canceled = ReadCancellation()
    canceled.cancel()
    for kind in [MediaKind.photo, .video] {
        #expect(throws: CancellationError.self) {
            try generator.thumbnailJPEG(
                atPath: missingPath, kind: kind, spec: spec, cancellation: canceled
            )
        }
    }
}

@Test func fakeThumbnailGeneratorSatisfiesContract() throws {
    let stillFile = PictureSource.SeenFile(size: 100, modifiedAt: 1_000)
    let generator = FakeThumbnailGenerator(sources: [
        "/fixtures/still.jpg": FakeThumbnailSource(width: 700, height: 350, file: stillFile),
        "/fixtures/video.mp4": FakeThumbnailSource(width: 800, height: 400),
    ])
    try assertThumbnailGeneratorContract(
        generator,
        stillPath: "/fixtures/still.jpg",
        stillFile: stillFile,
        videoPath: "/fixtures/video.mp4",
        missingPath: "/fixtures/missing.jpg"
    )
}

@Test func chidoriImageDecoderThumbnailGeneratorSatisfiesContract() throws {
    try assertImageDecoderContract(includingVideo: false)
}

@Test(.enabled(if: VideoTools.shouldRunTests, "ffmpeg is not installed"))
func chidoriImageDecoderThumbnailGeneratorSatisfiesContractWithVideo() throws {
    try assertImageDecoderContract(includingVideo: true)
}

private func assertImageDecoderContract(includingVideo: Bool) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-contract-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let stillURL = directory.appendingPathComponent("still.jpg")
    let still = try contractJPEG(width: 700, height: 350)
    try still.write(to: stillURL)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: stillURL.path)

    var videoPath: String?
    if includingVideo {
        let url = directory.appendingPathComponent("video.mp4")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: VideoTools.ffmpeg)
        process.arguments = [
            "-v", "error", "-y",
            "-f", "lavfi", "-i", "testsrc=size=800x400:rate=5:duration=0.2",
            "-c:v", "mpeg4", url.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        _ = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        videoPath = url.path
    }

    let generator = ChidoriImageDecoder(
        videoExecutablePath: "/nonexistent/ffprobe",
        videoPosterExecutablePath: VideoTools.ffmpeg
    )
    try assertThumbnailGeneratorContract(
        generator,
        stillPath: stillURL.path,
        stillFile: PictureSource.SeenFile(size: Int64(still.count), modifiedAt: 1_700_000_000_000),
        videoPath: videoPath,
        missingPath: directory.appendingPathComponent("missing.jpg").path
    )
}
