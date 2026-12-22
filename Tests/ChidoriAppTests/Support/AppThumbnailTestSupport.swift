import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

final class AppTestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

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

    /// For fakes of ports that block their thread, such as `ImageDecoder`.
    func blockUntilOpen() {
        while !lock.withLock({ isOpen }) {
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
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
        for _ in 0..<200 {
            if hasStarted(path) {
                return
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedPaths.count
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        record(path)
        await gate.wait()
        do {
            try Task.checkCancellation()
            return Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])
        } catch {
            recordCancellation()
            throw error
        }
    }
}
