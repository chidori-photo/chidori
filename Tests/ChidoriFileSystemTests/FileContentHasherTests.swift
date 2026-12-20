import CryptoKit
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

@Test func quickFingerprintSamplesHeadMiddleAndTailForLargeFiles() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()
    let URL = directory.appendingPathComponent("large.bin")
    let sampleSize = 65_536
    let totalSize = 200_000
    var data = Data((0..<totalSize).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    try data.write(to: URL)

    let firstOffset = 0
    let middleOffset = (totalSize - sampleSize) / 2
    let tailOffset = totalSize - sampleSize
    var sampled = Data()
    sampled.append(data[firstOffset..<(firstOffset + sampleSize)])
    sampled.append(data[middleOffset..<(middleOffset + sampleSize)])
    sampled.append(data[tailOffset..<totalSize])

    let expected = try ContentFingerprint(fileSize: Int64(totalSize), sha256: sha256Hex(sampled))
    let actual = try await hasher.quickFingerprint(atPath: URL.path)
    #expect(actual == expected)

    // A byte outside the sampled ranges does not affect the fingerprint.
    data[65_536 + 10] ^= 0xFF
    data[tailOffset - 10] ^= 0xFF
    try data.write(to: URL)
    #expect(try await hasher.quickFingerprint(atPath: URL.path) == expected)

    // A byte inside the middle sample changes it.
    data[middleOffset + 100] ^= 0xFF
    try data.write(to: URL)
    #expect(try await hasher.quickFingerprint(atPath: URL.path) != expected)
}

@Test func quickFingerprintRejectsMissingDirectoriesSymlinksAndCancellation() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()
    let missing = directory.appendingPathComponent("missing.bin")
    let file = directory.appendingPathComponent("target.bin")
    try Data("target".utf8).write(to: file)
    let link = directory.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    await #expect(throws: ContentHashingError.notFound) {
        _ = try await hasher.quickFingerprint(atPath: missing.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: directory.path)
    }
    await #expect(throws: ContentHashingError.notRegularFile) {
        _ = try await hasher.quickFingerprint(atPath: link.path)
    }

    let task = Task {
        while !Task.isCancelled {
            await Task.yield()
        }
        return try await hasher.quickFingerprint(atPath: file.path)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}
