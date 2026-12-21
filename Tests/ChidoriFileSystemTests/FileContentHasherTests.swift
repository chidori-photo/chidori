import CryptoKit
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriFileSystem

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-hasher-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        signaled = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if signaled {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

@Test func quickFingerprintHashesWholeSmallAndEmptyFiles() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()

    let small = directory.appendingPathComponent("small.bin")
    try Data("abc".utf8).write(to: small)
    let smallFingerprint = try await hasher.quickFingerprint(atPath: small.path)
    #expect(smallFingerprint.fileSize == 3)
    #expect(smallFingerprint.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    let empty = directory.appendingPathComponent("empty.bin")
    try Data().write(to: empty)
    let emptyFingerprint = try await hasher.quickFingerprint(atPath: empty.path)
    #expect(emptyFingerprint.fileSize == 0)
    #expect(emptyFingerprint.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
}

@Test func quickFingerprintHandlesSamplingBoundarySizes() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()
    let sampleSize = 65_536
    let threshold = sampleSize * 3

    for totalSize in [threshold, threshold + 1] {
        let data = Data((0..<totalSize).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
        let file = directory.appendingPathComponent("boundary-\(totalSize).bin")
        try data.write(to: file)
        let hashedData: Data
        if totalSize <= threshold {
            hashedData = data
        } else {
            let middle = (totalSize - sampleSize) / 2
            var combined = Data()
            combined.append(data[0..<sampleSize])
            combined.append(data[middle..<(middle + sampleSize)])
            combined.append(data[(totalSize - sampleSize)..<totalSize])
            hashedData = combined
        }
        let expected = try ContentFingerprint(
            fileSize: Int64(totalSize),
            sha256: sha256Hex(hashedData)
        )
        #expect(try await hasher.quickFingerprint(atPath: file.path) == expected)
    }
}

@Test func quickFingerprintSamplesHeadMiddleAndTailForLargeFiles() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()
    let url = directory.appendingPathComponent("large.bin")
    let sampleSize = 65_536
    let totalSize = 200_000
    let original = Data((0..<totalSize).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    try original.write(to: url)

    let firstOffset = 0
    let middleOffset = (totalSize - sampleSize) / 2
    let tailOffset = totalSize - sampleSize
    var sampled = Data()
    sampled.append(original[firstOffset..<(firstOffset + sampleSize)])
    sampled.append(original[middleOffset..<(middleOffset + sampleSize)])
    sampled.append(original[tailOffset..<totalSize])

    let expected = try ContentFingerprint(fileSize: Int64(totalSize), sha256: sha256Hex(sampled))
    #expect(try await hasher.quickFingerprint(atPath: url.path) == expected)

    // Mutations inside each sampled range change the fingerprint.
    for index in [100, middleOffset + 100, tailOffset + 100] {
        var mutated = original
        mutated[index] ^= 0xFF
        try mutated.write(to: url)
        #expect(try await hasher.quickFingerprint(atPath: url.path) != expected)
    }

    // Bytes outside the sampled ranges do not affect the fingerprint.
    var gapMutation = original
    gapMutation[65_536 + 10] ^= 0xFF
    gapMutation[tailOffset - 10] ^= 0xFF
    try gapMutation.write(to: url)
    #expect(try await hasher.quickFingerprint(atPath: url.path) == expected)
}

@Test func quickFingerprintRejectsMissingDirectoriesSymlinksFIFOsAndSockets() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()
    let missing = directory.appendingPathComponent("missing.bin")
    let file = directory.appendingPathComponent("target.bin")
    try Data("target".utf8).write(to: file)
    let link = directory.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let fifo = directory.appendingPathComponent("pipe")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    let socketPath = directory.appendingPathComponent("s").path
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let pathBytes = Array(socketPath.utf8CString)
    #expect(pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        let buffer = raw.bindMemory(to: CChar.self)
        for (index, byte) in pathBytes.enumerated() {
            buffer[index] = byte
        }
    }
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(socketFD >= 0)
    let bindResult = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bound in
            bind(socketFD, bound, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    #expect(bindResult == 0)
    defer { close(socketFD) }

    await #expect(throws: ContentHashingError.notFound) {
        _ = try await hasher.quickFingerprint(atPath: missing.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: directory.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: link.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: fifo.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: socketPath)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: "/dev/null")
    }
}

@Test func quickFingerprintHonorsCancellationBeforeAndDuringInFlightWork() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("file.bin")
    try Data("abc".utf8).write(to: file)
    let hasher = FileContentHasher()

    let preCancelled = Task {
        while !Task.isCancelled {
            await Task.yield()
        }
        return try await hasher.quickFingerprint(atPath: file.path)
    }
    preCancelled.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await preCancelled.value
    }

    for shouldFail in [true, false] {
        let started = Signal()
        let gate = DispatchSemaphore(value: 0)
        let hooked = FileContentHasher(operation: { _ in
            #expect(!Thread.isMainThread)
            started.signal()
            gate.wait()
            if shouldFail {
                throw ContentHashingError.notFound
            }
            return try ContentFingerprint(
                fileSize: 0,
                sha256: String(repeating: "a", count: 64)
            )
        })
        let task = Task {
            try await hooked.quickFingerprint(atPath: "/synthetic")
        }
        await started.wait()
        task.cancel()
        gate.signal()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}
