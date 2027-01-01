// No feature file: a test fake keeps to its port's contract.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@Test func fakeHasherChecksTheFilesSizeTimeKindAndPresence() throws {
    let root = "/Library"
    let fileSystem = FakeFileSystem([
        root: [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Folder", kind: .directory),
        ]
    ])
    let expected = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let hasher = FakeHasher(fingerprint: expected, fileSystem: fileSystem)
    #expect(try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 1_000) == expected)
    #expect(throws: ContentHashingError.fileChanged) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 99, modifiedAt: 1_000)
    }
    #expect(throws: ContentHashingError.fileChanged) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 999)
    }
    #expect(throws: ContentHashingError.notRegularFile) {
        _ = try hasher.quickFingerprint(atPath: root + "/Folder", size: 100, modifiedAt: 1_000)
    }
    #expect(throws: ContentHashingError.notFound) {
        _ = try hasher.quickFingerprint(atPath: root + "/missing.jpg", size: 100, modifiedAt: 1_000)
    }
    fileSystem.setFailure(.unavailable, at: root + "/a.jpg")
    #expect(throws: ContentHashingError.unavailable) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 1_000)
    }
}
