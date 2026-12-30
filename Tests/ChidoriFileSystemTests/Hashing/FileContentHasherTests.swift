// Covers features/indexing/quick-content-hash.feature.
import CryptoKit
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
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

// MARK: - The same for good

/// Sizes around the memory pages of 16 KiB, the samples of 64 KiB and the 192 KiB up to which the
/// whole file is read. In the larger ones, the samples in the middle and at the end begin at odd
/// places. The hashes are those of the version from before the hasher went past the Mac's memory
/// (#1246). The catalog is full of them, so they may never change.
private let fingerprints: [(size: Int, sha256: String)] = [
    (1, "d4f09e5c5af99a24c7e304ca7997d26cb00901697de08a49be0d46ab5839b614"),
    (16_383, "aea6743df9117a713de9b9713aa6241a1f80103bb919a971e5fa2f1de9dc97d4"),
    (16_384, "8faa7d74eef4215b947267a47a7777e7c2b3c4c6dcc50ca143bf24ff4b576cb8"),
    (16_385, "7a64e9d2a657393c9cfbd78008545c426df7337f33b014c7ce7c992d3f1e06f0"),
    (65_535, "7261eb339c45b70ae6d82dd47d6062a0e7eabae976c0aad9f926c0ef159f3cda"),
    (65_536, "e2605ecbb92706df85391e62a36c01c968f32dca2ed49f7b5c37a2d10bed964b"),
    (65_537, "565db7a8b2025b96d6c12abc08ac11c9a28013a76c48ef9ad085c897394e527d"),
    (81_920, "171a6be53aa7f65a3b799d48c6a029a64d339fcb4eaafe798d68282513d1e192"),
    (131_071, "958942493741a206fa088c1a391097f53d2cdb760367b01c1e399780a2eb906f"),
    (131_072, "ab9d431bfd1ff142cee63695795dd7e151666cd9eb4880923900850c320882de"),
    (131_073, "e50ccc401fd39d912b7a9c2a44f01893919d872b798e1b4b3a028dfb13281372"),
    (196_607, "0c96fa97a0cadb0c13f42c32cec0b8dac16de4e93338f6d080e55178ce858c5e"),
    (196_608, "db69c0d46c413b913ae513d1d4c94c99d9934f0d92b0107ad9f9832dd75177e2"),
    (196_609, "9cd99d4b377e7d14a75bca87df933b496b0edd7c80c6562815e078487392ef35"),
    (196_610, "8341972b4997f53c053680d83baedceaba30c3b35b78ba28f4edfa7e618ded07"),
    (196_611, "f9302b452fb4e2c3c58e77c6ef8717832d117d52435d299f6f569665b88d2c3e"),
    (212_993, "dd98b2a12497c8b48c0efa75fe54f73f1c390d5334f1af3e7ee8960d13f069f6"),
    (229_376, "8adb343472e8f9ce0bf9e0f814368c476d35108eb74160482732ecd37b41effc"),
    (262_144, "852a18c168fa6a8dcb06335fe69d5c9d14d590c4f18698f25c4ca0ee41d25595"),
    (1_000_123, "b882499d788c4853ce11419dbee25ea69cc14a2227ef17182d228f5157b75bb9"),
    (1_048_576, "9f78da112781882eb44af4be8d627c9315050f0ac185f097100ea93ecb79428f"),
]

@Test func fingerprintsStayTheSameForGood() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("photo.jpg")
    // No part of it is like another, so a sample from another place would show.
    let content = Data((0..<(fingerprints.map(\.size).max() ?? 0)).map { number in
        UInt8(truncatingIfNeeded: (UInt64(number + 1) &* 0x9E37_79B9_7F4A_7C15) >> 53)
    })
    for (size, sha256) in fingerprints {
        try content.prefix(size).write(to: file)
        #expect(try FileContentHasher().quickFingerprint(atPath: file.path).sha256 == sha256, "\(size) bytes")
    }
}

// The Mac's memory can still have the content of a photo that another one with the same size and
// time has replaced. That only happens on the NAS. What shows here as well is whether the hasher
// uses that memory: then the file is in it afterwards.
@Test func fingerprintLeavesNothingOfAPhotoInTheMacsMemory() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("photo.jpg")
    for size in [100_000, 1_000_123] {
        try Data(repeating: 7, count: size).write(to: file)
        try MacMemory.forget(fileAtPath: file.path)
        try #require(try MacMemory.pages(ofFileAtPath: file.path) == 0)
        _ = try FileContentHasher().quickFingerprint(atPath: file.path)
        #expect(try MacMemory.pages(ofFileAtPath: file.path) == 0)
        // An ordinary read shows that this can tell.
        _ = try Data(contentsOf: file)
        #expect(try MacMemory.pages(ofFileAtPath: file.path) > 0)
    }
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
