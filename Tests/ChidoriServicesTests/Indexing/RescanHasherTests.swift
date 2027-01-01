// No feature file: a test fake keeps to its port's contract.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

@Test func rescanHasherChecksTheFilesSizeTimeKindAndPresence() throws {
    let root = rescanAbsolute("Library/2024")
    let fileSystem = TestFileSystem()
    fileSystem.set(root, [
        regularEntry("a.jpg", size: 100, modified: 1_000),
        regularEntry("later.jpg", size: 100, modified: 5_400),
        FileEntry(name: "Folder", kind: .directory),
    ])
    let expected = try fingerprint("a")
    let hasher = RescanHasher(outcomes: [
        root + "/a.jpg": .success(expected),
        root + "/later.jpg": .success(expected),
    ])
    hasher.setFileSystem(fileSystem)
    #expect(try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 1_000) == expected)
    // Only whole seconds count, so 5.400 and 5.000 are the same file.
    #expect(try hasher.quickFingerprint(atPath: root + "/later.jpg", size: 100, modifiedAt: 5_000) == expected)
    #expect(throws: ContentHashingError.fileChanged) {
        _ = try hasher.quickFingerprint(atPath: root + "/later.jpg", size: 100, modifiedAt: 4_000)
    }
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
    #expect(throws: ContentHashingError.notFound) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg/below", size: 100, modifiedAt: 1_000)
    }
    for (fileError, hashingError) in [
        (FileSystemError.permissionDenied, ContentHashingError.permissionDenied),
        (.unavailable, .unavailable),
        (.timedOut, .unavailable),
        (.ioFailure(5), .ioFailure(5)),
    ] {
        fileSystem.fail(root + "/a.jpg", fileError)
        #expect(throws: hashingError) {
            _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 100, modifiedAt: 1_000)
        }
    }
}

/// `makeRescanIndexer` gives the file system to a `RescanHasher`, so its file checks are active.
@Test func makeRescanIndexerChecksTheListedFileWithRescanHasher() throws {
    let catalog = try makeRescanCatalog()
    let root = rescanAbsolute("Library/2024")
    let fileSystem = TestFileSystem()
    fileSystem.set(root, [regularEntry("a.jpg", size: 100, modified: 1_000)])
    let hasher = RescanHasher(outcomes: [root + "/a.jpg": .success(try fingerprint("a"))])
    _ = makeRescanIndexer(
        catalog: catalog, fileSystem: fileSystem, decoder: makeRescanDecoder(), hasher: hasher
    )
    #expect(throws: ContentHashingError.fileChanged) {
        _ = try hasher.quickFingerprint(atPath: root + "/a.jpg", size: 99, modifiedAt: 1_000)
    }
}
