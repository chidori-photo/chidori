import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Holds whatever waits for it until the test opens it.
final class AppTestGate: @unchecked Sendable {
    /// A lock that can also wake the threads in `blockUntilOpen`.
    private let lock = NSCondition()
    /// The threads that wait don't belong to a test, so a report has to name it.
    private let testName = Test.current?.name ?? "a test"
    private let threads: BlockedPoolThreads
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(threads: BlockedPoolThreads = .shared) {
        self.threads = threads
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
        threads.hold(for: testName) {
            let deadline = SuspendingClock.now + hangLimit
            let opened = lock.withLock {
                while !isOpen, SuspendingClock.now < deadline {
                    _ = lock.wait(until: Date(timeIntervalSinceNow: 1))
                }
                return isOpen
            }
            if !opened {
                Issue.record("Gave up waiting for \(testName) to open a gate")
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
    ) throws -> Data {
        record(path)
        cancellation.onCancel { self.recordCancellation() }
        gate.blockUntilOpen()
        return Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
    }
}
