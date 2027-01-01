import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Holds whatever waits for it until the test opens it.
final class AppTestGate: @unchecked Sendable {
    /// A lock that can also wake the threads in `blockUntilOpen`.
    private let lock = NSCondition()
    private let test: TestInCharge
    private let threads: BlockedPoolThreads
    private var isOpen = false
    private var blockedThreads = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(threads: BlockedPoolThreads = .shared) {
        self.threads = threads
        test = TestInCharge()
    }

    private func suspendUntilOpen() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func wait() async {
        await suspendUntilOpen()
    }

    /// For fakes of ports that block their thread, such as `ImageDecoder`. A gate
    /// that a test never opens is reported, and then lets the thread go on.
    func blockUntilOpen() {
        let isClosed = lock.withLock {
            blockedThreads += isOpen ? 0 : 1
            return !isOpen
        }
        guard isClosed else {
            return
        }
        defer {
            lock.withLock {
                blockedThreads -= 1
                lock.broadcast()
            }
        }
        threads.hold(for: test) {
            let deadline = SuspendingClock.now + hangLimit
            let opened = lock.withLock {
                while !isOpen, SuspendingClock.now < deadline {
                    _ = lock.wait(until: Date(timeIntervalSinceNow: 1))
                }
                return isOpen
            }
            if !opened {
                test.record("Gave up waiting for \(test.name) to open a gate")
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.broadcast()
        lock.unlock()
        for waiter in pending {
            waiter.resume()
        }
    }

    /// Whether a thread waits in `blockUntilOpen` now.
    var isBlocking: Bool { lock.withLock { blockedThreads > 0 } }

    /// Opens it, and returns once no thread waits in `blockUntilOpen` anymore. Then the
    /// caller may hold up one itself, without a moment in which both are held up. It gives
    /// up after the hang limit and names the test still waiting for the threads to let go.
    func openAndLetGo(sourceLocation: SourceLocation = #_sourceLocation) {
        open()
        let deadline = hangDeadline()
        let hasLetGo = lock.withLock { () -> Bool in
            while blockedThreads > 0, Date() < deadline {
                _ = lock.wait(until: deadline)
            }
            return blockedThreads == 0
        }
        if !hasLetGo {
            test.record("Gave up waiting for \(test.name): a blocked thread did not let go",
                sourceLocation: sourceLocation)
        }
    }
}

final class GatedThumbnailGenerator: ThumbnailGenerator, @unchecked Sendable {
    let gate = AppTestGate()
    private let lock = NSLock()
    private var recordedPaths: [String] = []
    private var cancelledInvocations = 0

    private func record(_ path: String) {
        lock.lock()
        recordedPaths.append(path)
        lock.unlock()
    }

    private func recordCancellation() {
        lock.lock()
        cancelledInvocations += 1
        lock.unlock()
    }

    /// Counts a cancellation at once, also while the gate is still closed.
    var cancelledCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancelledInvocations
    }

    private func hasStarted(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths.contains(path)
    }

    func waitUntilStarted(_ path: String) async {
        await waitUntil { self.hasStarted(path) }
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths.count
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> ReadPicture {
        record(path)
        cancellation.onCancel { self.recordCancellation() }
        gate.blockUntilOpen()
        return ReadPicture(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9]), file: nil)
    }
}

/// Turns each byte of a file into a gray pixel, so the made-up files of the other fakes
/// needn't be pictures. Notes its calls, and counts those on the main thread.
final class FakeThumbnailDecoder: ThumbnailDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private let gate: AppTestGate?
    private var decoded: [Data] = []
    private var mainThreadCalls = 0

    /// - Parameter gate: Holds every call. It blocks one of Swift's few shared threads, so let
    ///   only one call run at a time then (`maxDecodes`).
    init(gate: AppTestGate? = nil) {
        self.gate = gate
    }

    /// The files in the order in which decoding began.
    var files: [Data] { lock.withLock { decoded } }
    var callCount: Int { files.count }
    var mainThreadCallCount: Int { lock.withLock { mainThreadCalls } }

    static func pixels(of file: Data) -> Data {
        Data(file.flatMap { [$0, $0, $0, 255] })
    }

    func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto {
        lock.withLock {
            decoded.append(jpeg)
            mainThreadCalls += Thread.isMainThread ? 1 : 0
        }
        gate?.blockUntilOpen()
        guard let size = PixelSize(width: jpeg.count, height: 1),
              let photo = LargePhoto(size: size, fullSize: size, pixels: Self.pixels(of: jpeg)) else {
            throw .damaged
        }
        return photo
    }
}

/// Holds what the app does when memory is short, so that a test can cause it.
final class FakeMemoryPressure: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [@Sendable () -> Void] = []

    func observe(_ action: @escaping @Sendable () -> Void) -> any Sendable {
        lock.withLock { actions.append(action) }
        return self
    }

    func occur() {
        lock.withLock { actions }.forEach { $0() }
    }
}
