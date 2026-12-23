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

private extension FileContentHasher {
    /// Reads a file that is still as a lookup finds it.
    func quickFingerprint(atPath path: String) throws -> ContentFingerprint {
        let entry = try LocalFileSystem().entry(atPath: path)
        return try quickFingerprint(
            atPath: path, size: entry?.fileSize ?? 0, modifiedAt: entry?.modifiedAt ?? 0
        )
    }
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-hasher-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func quickFingerprintHashesWholeSmallAndEmptyFiles() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let hasher = FileContentHasher()

    let small = directory.appendingPathComponent("small.bin")
    try Data("abc".utf8).write(to: small)
    let smallFingerprint = try hasher.quickFingerprint(atPath: small.path)
    #expect(smallFingerprint.fileSize == 3)
    #expect(smallFingerprint.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    let empty = directory.appendingPathComponent("empty.bin")
    try Data().write(to: empty)
    let emptyFingerprint = try hasher.quickFingerprint(atPath: empty.path)
    #expect(emptyFingerprint.fileSize == 0)
    #expect(emptyFingerprint.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
}

@Test func quickFingerprintHandlesSamplingBoundarySizes() throws {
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
        #expect(try hasher.quickFingerprint(atPath: file.path) == expected)
    }
}

@Test func quickFingerprintSamplesHeadMiddleAndTailForLargeFiles() throws {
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
    #expect(try hasher.quickFingerprint(atPath: url.path) == expected)

    // Mutations inside each sampled range change the fingerprint.
    for index in [100, middleOffset + 100, tailOffset + 100] {
        var mutated = original
        mutated[index] ^= 0xFF
        try mutated.write(to: url)
        #expect(try hasher.quickFingerprint(atPath: url.path) != expected)
    }

    // Bytes outside the sampled ranges do not affect the fingerprint.
    var gapMutation = original
    gapMutation[65_536 + 10] ^= 0xFF
    gapMutation[tailOffset - 10] ^= 0xFF
    try gapMutation.write(to: url)
    #expect(try hasher.quickFingerprint(atPath: url.path) == expected)
}

// Listings get times from Foundation and the hasher from `fstat`. If they
// rounded differently, such a file would never get a fingerprint.
@Test(arguments: [0, 999_400_000, 999_700_000, 999_999_999])
func quickFingerprintAcceptsTheTimeFromAListing(nanoseconds: Int) throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("photo.jpg")
    try Data("abc".utf8).write(to: file)
    let time = timespec(tv_sec: 1_700_000_000, tv_nsec: nanoseconds)
    #expect(utimensat(AT_FDCWD, file.path, [time, time], 0) == 0)

    let entry = try #require(try LocalFileSystem().listDirectory(atPath: directory.path).first)
    let fingerprint = try FileContentHasher().quickFingerprint(
        atPath: file.path,
        size: try #require(entry.fileSize),
        modifiedAt: try #require(entry.modifiedAt)
    )
    #expect(fingerprint.sha256 == sha256Hex(Data("abc".utf8)))
}

@Test func quickFingerprintIsOfTheOpenFileWhenAnotherTakesItsNameMeanwhile() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("photo.jpg")
    let other = directory.appendingPathComponent("other.jpg")
    try Data("abc".utf8).write(to: file)
    try Data("xyz".utf8).write(to: other)
    let hasher = FileContentHasher(afterReading: {
        guard rename(other.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    })
    #expect(try hasher.quickFingerprint(atPath: file.path).sha256 == sha256Hex(Data("abc".utf8)))
}

@Test func quickFingerprintRejectsMissingDirectoriesSymlinksFIFOsAndSockets() throws {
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

    #expect(throws: ContentHashingError.notFound) {
        _ = try hasher.quickFingerprint(atPath: missing.path)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: directory.path)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: link.path)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: fifo.path)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: socketPath)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: "/dev/null")
    }
}

/// Within the same second, listings can't tell the two apart, but the open file can.
@Test func quickFingerprintRejectsAFileRewrittenWithinTheSameSecond() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("photo.jpg")
    @Sendable func write(_ text: String, nanoseconds: Int) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        let time = timespec(tv_sec: 1_700_000_000, tv_nsec: nanoseconds)
        guard utimensat(AT_FDCWD, file.path, [time, time], 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    try Data().write(to: file)
    try write("abc", nanoseconds: 100_000_000)
    let hasher = FileContentHasher(afterReading: { try write("xyz", nanoseconds: 200_000_000) })

    #expect(throws: ContentHashingError.fileChanged) {
        try hasher.quickFingerprint(atPath: file.path, size: 3, modifiedAt: 1_700_000_000_000)
    }
}
