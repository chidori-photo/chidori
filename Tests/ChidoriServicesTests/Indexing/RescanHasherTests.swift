// No feature file: a test fake keeps to its port's contract.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriServices

@Test func rescanHasherChecksTheFilesSizeTimeKindAndPresence() throws {
    let root = rescanAbsolute("Library/2024")
    let fileSystem = TestFileSystem()
    fileSystem.set(root, [
        regularEntry("a.jpg", size: 100, modified: 1_000),
        FileEntry(name: "Folder", kind: .directory),
    ])
    let expected = try fingerprint("a")
    let hasher = RescanHasher(outcomes: [root + "/a.jpg": .success(expected)])
    hasher.setFileSystem(fileSystem)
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
    fileSystem.fail(root + "/a.jpg", .unavailable)
    #expect(throws: ContentHashingError.unavailable) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 1_000)
    }
}
