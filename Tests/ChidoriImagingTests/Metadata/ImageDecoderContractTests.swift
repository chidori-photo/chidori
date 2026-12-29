// Covers features/indexing/metadata-readers.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriImaging

/// A decoder with what the contract needs of its surroundings.
private struct DecoderFixture: Sendable {
    let decoder: any ImageDecoder
    let photo: String
    let damagedPhoto: String
    /// Reading this video goes on until it is canceled.
    let endlessVideo: String
    /// Whether anything has begun to read the video.
    let hasBegun: @Sendable () -> Bool
}

/// What every `ImageDecoder` does, as its port says.
private func assertImageDecoderContract(_ fixture: DecoderFixture) async throws {
    let decoder = fixture.decoder
    let photo = try decoder.photoMetadata(atPath: fixture.photo)
    #expect(photo.width ?? 0 > 0)
    #expect(photo.height ?? 0 > 0)
    #expect(throws: ImageDecodingError.unreadable) {
        try decoder.photoMetadata(atPath: fixture.damagedPhoto)
    }

    let tooLate = ReadCancellation()
    tooLate.cancel()
    #expect(throws: CancellationError.self) {
        try decoder.videoMetadata(atPath: fixture.endlessVideo, cancellation: tooLate)
    }
    #expect(!fixture.hasBegun(), "a read that was canceled before reads nothing")

    let cancellation = ReadCancellation()
    // The call blocks its thread, so another task cancels it, also if the read never begins.
    let canceling = Task {
        let deadline = ContinuousClock.now + .seconds(20)
        while !fixture.hasBegun(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        cancellation.cancel()
    }
    #expect(throws: CancellationError.self, "never an error that says the video is damaged") {
        try decoder.videoMetadata(atPath: fixture.endlessVideo, cancellation: cancellation)
    }
    try await canceling.value
    #expect(fixture.hasBegun())
}

@Test func theRealDecoderSatisfiesTheContract() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-decoder-contract-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = directory.appendingPathComponent("photo.jpg")
    try PhotoFile.jpeg.content().write(to: photo)
    let damaged = directory.appendingPathComponent("damaged.jpg")
    try Data([0, 1, 2, 3]).write(to: damaged)
    // Stands for ffprobe while it waits for a slow NAS.
    let started = directory.appendingPathComponent("started").path
    let probe = directory.appendingPathComponent("probe")
    try Data("#!/bin/sh\ntouch '\(started)'\nexec tail -f /dev/null\n".utf8).write(to: probe)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)

    try await assertImageDecoderContract(DecoderFixture(
        // The limit only ends a failing test.
        decoder: ChidoriImageDecoder(videoExecutablePath: probe.path, videoTimeoutSeconds: 40),
        photo: photo.path, damagedPhoto: damaged.path, endlessVideo: "video.mov",
        hasBegun: { FileManager.default.fileExists(atPath: started) }))
}

@Test func theFakeDecoderSatisfiesTheContract() async throws {
    let decoder = FakeDecoder(video: { _, cancellation in
        let canceled = DispatchSemaphore(value: 0)
        cancellation.onCancel { canceled.signal() }
        // The limit only ends a failing test.
        _ = canceled.wait(timeout: .now() + 40)
        // What a tool that is stopped halfway looks like.
        throw ImageDecodingError.unreadable
    }, before: {
        if $0 == "damaged.jpg" { throw ImageDecodingError.unreadable }
    })
    try await assertImageDecoderContract(DecoderFixture(
        decoder: decoder, photo: "photo.jpg", damagedPhoto: "damaged.jpg", endlessVideo: "video.mov",
        hasBegun: { !decoder.videoPaths.isEmpty }))
}
