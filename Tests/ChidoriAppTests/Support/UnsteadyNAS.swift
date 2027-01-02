import Foundation
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// A NAS that can go away or stop answering, as the volume, the connection check and the
/// thumbnails see it.
final class UnsteadyNAS: VolumeConnection, ThumbnailGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private var isMounted = true
    private var sessionID: UInt64 = 1
    private var answers = true
    private var errors: [String: any Error] = [:]
    private var results: [String: UncachedReadResult] = [:]
    private var defaultResult = UncachedReadResult.succeeded
    private var readNames: [String] = []
    private var checkReads = 0
    private var checks = 0
    private var gate: AppTestGate?
    private var failsNextCheckRead = false

    /// Finds the volume while it is mounted.
    let mountResolver = FakeMountResolver(path: "/Volumes/Test")

    func setMounted(_ value: Bool) {
        lock.withLock {
            isMounted = value
            mountResolver.setPath(value ? "/Volumes/Test" : nil)
        }
    }

    /// Unmounts the volume and mounts it again at once, so that no look finds it gone.
    func mountAnew() { lock.withLock { sessionID += 1 } }

    /// Without an answer, every read fails although the volume is mounted.
    func setAnswers(_ value: Bool) { lock.withLock { answers = value } }

    /// Makes the thumbnail of this photo fail while everything else can be read, or with nil,
    /// lets it load.
    func fail(_ name: String, with error: ImageDecodingError?) { lock.withLock { errors[name] = error } }

    /// The same for a photo that can be read, but has no picture in it.
    func damage(_ name: String) { lock.withLock { errors[name] = LargePhotoError.damaged } }

    /// Sets how connection checks read a file, or every file without its own result.
    func setResult(_ result: UncachedReadResult, atPath path: String? = nil) {
        lock.withLock {
            if let path {
                results[path] = result
            } else {
                defaultResult = result
            }
        }
    }

    /// Makes the reads of connection checks hang until the gate opens.
    func hold(with gate: AppTestGate?) { lock.withLock { self.gate = gate } }

    /// Makes one read of a connection check fail, such as one that is held.
    func failNextCheckRead() { lock.withLock { failsNextCheckRead = true } }

    /// The names of the photos whose thumbnails were asked for, in that order.
    var askedNames: [String] { lock.withLock { readNames } }
    /// How often a connection check looked for the volume, which each does more than once.
    var checkCount: Int { lock.withLock { checks } }
    /// How many files connection checks have begun to read. While no file is gone, each check of
    /// a mounted volume reads one.
    var checkReadCount: Int { lock.withLock { checkReads } }

    func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock {
            checks += 1
            return isMounted ? VolumeMount(path: "/Volumes/Test", sessionID: sessionID) : nil
        }
    }

    func readFirstBytes(atPath path: String) -> UncachedReadResult {
        let gate = lock.withLock {
            checkReads += 1
            return self.gate
        }
        gate?.blockUntilOpen()
        return lock.withLock {
            if failsNextCheckRead {
                failsNextCheckRead = false
                return .failed
            }
            guard isMounted, answers else { return .failed }
            return results[path] ?? defaultResult
        }
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> ReadPicture {
        try lock.withLock {
            let name = String(path.split(separator: "/").last ?? "")
            readNames.append(name)
            guard isMounted, answers else {
                throw ImageDecodingError.unreadable
            }
            if let error = errors[name] {
                throw error
            }
            return ReadPicture(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9]), file: nil)
        }
    }
}

/// Pauses that end when the test says so, or when their task is canceled.
final class ManualPauses: @unchecked Sendable {
    private let lock = NSLock()
    private var current: AsyncStream<Void>.Continuation?
    private var lengths: [Duration] = []

    var startedCount: Int { lock.withLock { lengths.count } }
    /// How long each pause was meant to take.
    var waits: [Duration] { lock.withLock { lengths } }

    func pause(for wait: Duration) async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        lock.withLock {
            lengths.append(wait)
            current = continuation
        }
        for await _ in stream {}
        try Task.checkCancellation()
    }

    /// Ends the pause that started last.
    func end() { lock.withLock { current }?.finish() }
}
