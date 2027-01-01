// Covers listings in features/indexing/entry-classification.feature and lookups
// in features/indexing/missing-files-and-folders.feature and
// features/indexing/folder-rescan.feature.
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import ChidoriFileSystem
import TestSupport

private protocol FileSystemContractFixture {
    var fileSystem: any FileSystem { get }
    var rootPath: String { get }
    /// Where the volume is mounted that has it.
    var mountPath: String { get }
    /// Makes every call for this path fail with `error`, if the fixture can. Real file systems
    /// can't be made to fail with a chosen error.
    func injectFailure(at path: String, with error: FileSystemError) -> Bool
    func tearDown() throws
}

private let photoModifiedAt: Int64 = 1_700_000_000_000
private let nestedModifiedAt: Int64 = 1_700_000_001_000

private struct LocalFixture: FileSystemContractFixture {
    let fileSystem: any FileSystem = LocalFileSystem()
    let rootURL: URL

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-fs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: rootURL.appendingPathComponent("Album", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: rootURL.appendingPathComponent("Empty", isDirectory: true),
            withIntermediateDirectories: true
        )
        let photoURL = rootURL.appendingPathComponent("photo.JPG")
        let nestedURL = rootURL.appendingPathComponent("Album/nested.txt")
        try Data("hello".utf8).write(to: photoURL)
        try Data().write(to: nestedURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: Double(photoModifiedAt) / 1000)],
            ofItemAtPath: photoURL.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: Double(nestedModifiedAt) / 1000)],
            ofItemAtPath: nestedURL.path
        )
        try FileManager.default.createSymbolicLink(
            at: rootURL.appendingPathComponent("link.jpg"),
            withDestinationURL: photoURL
        )
        try FileManager.default.createSymbolicLink(
            at: rootURL.appendingPathComponent("linkdir"),
            withDestinationURL: rootURL.appendingPathComponent("Album", isDirectory: true)
        )
        let fifoResult = rootURL.appendingPathComponent("pipe").path.withCString { mkfifo($0, 0o600) }
        if fifoResult != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    var rootPath: String { rootURL.path }
    var mountPath: String { rootURL.deletingLastPathComponent().path }

    func injectFailure(at path: String, with error: FileSystemError) -> Bool { false }
    func tearDown() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

/// The fakes that the tests of this target use, with the same files.
private struct FakeFixture: FileSystemContractFixture {
    let fileSystem: any FileSystem
    let rootPath: String
    var mountPath = testMountPath
    let failureInjector: ((String, FileSystemError) -> Void)?

    static let unsortedRootEntries = [
        FileEntry(name: "photo.JPG", kind: .regularFile, fileSize: 5, modifiedAt: photoModifiedAt),
        FileEntry(name: "linkdir", kind: .symlink),
        FileEntry(name: "Album", kind: .directory),
        FileEntry(name: "pipe", kind: .other),
        FileEntry(name: "link.jpg", kind: .symlink),
        FileEntry(name: "Empty", kind: .directory),
    ]

    static let albumEntries = [
        FileEntry(name: "nested.txt", kind: .regularFile, fileSize: 0, modifiedAt: nestedModifiedAt),
    ]

    static func testFileSystem() -> FakeFixture {
        let root = "/fake-root"
        let fake = TestFileSystem()
        // Deliberately unsorted; the contract verifies adapters sort by name.
        fake.set(root, unsortedRootEntries)
        fake.set(root + "/Album", albumEntries)
        return FakeFixture(fileSystem: fake, rootPath: root, failureInjector: { fake.fail($0, $1) })
    }

    static func appFileSystem() -> FakeFixture {
        let root = "/fake-root"
        let fake = FakeFileSystem([:])
        fake.setListing(unsortedRootEntries, at: root)
        fake.setListing(albumEntries, at: root + "/Album")
        return FakeFixture(fileSystem: fake, rootPath: root, failureInjector: { fake.setFailure($1, at: $0) })
    }

    static func nas() -> FakeFixture {
        let fake = FakeNAS()
        fake.addFolders("Library/Album", "Library/Empty")
        fake.addFile("Library/photo.JPG", size: 5, modified: photoModifiedAt)
        fake.addFile("Library/Album/nested.txt", size: 0, modified: nestedModifiedAt)
        fake.addEntry("Library/link.jpg", .symlink)
        fake.addEntry("Library/linkdir", .symlink)
        fake.addEntry("Library/pipe", .other)
        return FakeFixture(
            fileSystem: fake, rootPath: testMountPath + "/Library",
            failureInjector: { path, error in
                let relative = String(path.dropFirst(testMountPath.count + 1))
                fake.failListing(of: relative, error)
                fake.failLookup(of: relative, error)
                fake.failFolderTime(of: relative, error)
            }
        )
    }

    func injectFailure(at path: String, with error: FileSystemError) -> Bool {
        guard let failureInjector else { return false }
        failureInjector(path, error)
        return true
    }

    func tearDown() throws {}
}

private func assertFileSystemContract(_ fixture: any FileSystemContractFixture) throws {
    let entries = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath)
    #expect(entries.map(\.name) == ["Album", "Empty", "link.jpg", "linkdir", "photo.JPG", "pipe"])
    #expect(entries.map(\.kind) == [.directory, .directory, .symlink, .symlink, .regularFile, .other])

    let photo = try #require(entries.first(where: { $0.name == "photo.JPG" }))
    #expect(photo.fileSize == 5)
    #expect(photo.modifiedAt == photoModifiedAt)

    let link = try #require(entries.first(where: { $0.name == "link.jpg" }))
    #expect(link.kind == .symlink)
    #expect(link.fileSize == nil)

    let linkDir = try #require(entries.first(where: { $0.name == "linkdir" }))
    #expect(linkDir.kind == .symlink)
    #expect(linkDir.fileSize == nil)

    let album = try #require(entries.first(where: { $0.name == "Album" }))
    #expect(album.kind == .directory)
    #expect(album.fileSize == nil)

    let pipe = try #require(entries.first(where: { $0.name == "pipe" }))
    #expect(pipe.kind == .other)
    #expect(pipe.fileSize == nil)

    let empty = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/Empty")
    #expect(empty.isEmpty)

    let nested = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/Album")
    #expect(nested.map(\.name) == ["nested.txt"])
    #expect(nested.first?.kind == .regularFile)
    #expect(nested.first?.fileSize == 0)
    #expect(nested.first?.modifiedAt == nestedModifiedAt)

    let lookedUp = try ["Album", "photo.JPG", "link.jpg", "linkdir", "pipe", "Album/nested.txt"].map {
        try fixture.fileSystem.entryKind(atPath: fixture.rootPath + "/" + $0)
    }
    #expect(lookedUp == [.directory, .regularFile, .symlink, .symlink, .other, .regularFile])
    #expect(try fixture.fileSystem.entryKind(atPath: fixture.rootPath + "/missing") == nil)
    let photoEntry = try fixture.fileSystem.entry(atPath: fixture.rootPath + "/photo.JPG")
    #expect(photoEntry?.name == "photo.JPG")
    #expect(photoEntry?.kind == .regularFile)
    #expect(photoEntry?.fileSize == 5)
    #expect(photoEntry?.modifiedAt == photoModifiedAt)
    #expect(try fixture.fileSystem.entry(atPath: fixture.rootPath + "/link.jpg")?.kind == .symlink)
    #expect(try fixture.fileSystem.entry(atPath: fixture.rootPath + "/missing") == nil)
    #expect(throws: FileSystemError.notDirectory) {
        _ = try fixture.fileSystem.entry(atPath: fixture.rootPath + "/photo.JPG/below")
    }
    func opened(_ name: String) throws -> FileEntry? {
        try fixture.fileSystem.openedEntry(atPath: fixture.rootPath + "/" + name, onVolumeAt: fixture.mountPath)
    }
    for name in ["photo.JPG", "Album", "Album/nested.txt", "link.jpg", "linkdir", "pipe", "missing", "missing/below"] {
        #expect(try opened(name) == fixture.fileSystem.entry(atPath: fixture.rootPath + "/" + name), "\(name)")
    }
    #expect(throws: FileSystemError.notDirectory) { _ = try opened("photo.JPG/below") }
    _ = try fixture.fileSystem.folderModificationTime(atPath: fixture.rootPath + "/Album")
    #expect(throws: FileSystemError.notFound) {
        _ = try fixture.fileSystem.folderModificationTime(atPath: fixture.rootPath + "/missing")
    }
    // A fake can make paths fail as during an outage. Every failure but "not found" throws.
    let errors: [FileSystemError] = [.unavailable, .permissionDenied, .timedOut, .ioFailure(5)]
    for (index, error) in errors.enumerated() {
        let failing = fixture.rootPath + "/failing-\(index)"
        if fixture.injectFailure(at: failing, with: error) {
            #expect(throws: error) { _ = try fixture.fileSystem.entry(atPath: failing) }
            #expect(throws: error) { _ = try fixture.fileSystem.entryKind(atPath: failing) }
            #expect(throws: error) {
                _ = try fixture.fileSystem.openedEntry(atPath: failing, onVolumeAt: fixture.mountPath)
            }
            #expect(throws: error) {
                _ = try fixture.fileSystem.folderModificationTime(atPath: failing)
            }
            #expect(throws: error) { _ = try fixture.fileSystem.listDirectory(atPath: failing) }
        }
    }
    for name in ["photo.JPG", "linkdir"] {
        #expect(throws: FileSystemError.notDirectory, "\(name)") {
            _ = try fixture.fileSystem.folderModificationTime(atPath: fixture.rootPath + "/" + name)
        }
    }
    // Nothing can be below a file, but this says nothing about the name itself.
    #expect(throws: FileSystemError.notDirectory) {
        _ = try fixture.fileSystem.entryKind(atPath: fixture.rootPath + "/photo.JPG/below")
    }

    #expect(throws: FileSystemError.notFound) {
        _ = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/missing")
    }
    #expect(throws: FileSystemError.notDirectory) {
        _ = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/photo.JPG")
    }
    #expect(throws: FileSystemError.notDirectory) {
        _ = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/linkdir")
    }
}

@Test func localFileSystemSatisfiesContract() throws {
    let fixture = try LocalFixture()
    defer { try? fixture.tearDown() }
    try assertFileSystemContract(fixture)
}

/// What the times of folders on a NAS do (docs/benchmarks/folder-times.md), here with real files and in the
/// fake, because checks for changes rely on it.
@Test(arguments: [false, true])
func aFolderHasANewTimeAfterWhatHappensDirectlyInIt(isFake: Bool) throws {
    let old: Int64 = 1_600_000_000_000
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-times-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let nas = FakeNAS()
    nas.tellFolderTimes(by: FakeClock(1_700_000_000_000))
    let real = LocalFileSystem()
    let files = FileManager.default
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    if isFake {
        nas.addFolders("Library/A", "Library/A/Inside")
        nas.addFile("Library/A/a.jpg")
    } else {
        try files.createDirectory(at: url("Library/A/Inside"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: url("Library/A/a.jpg"))
    }
    func change(_ what: String, _ inFake: () -> Void, _ onDisk: () throws -> Void, isSeen: Bool) throws {
        if isFake {
            nas.setFolderTime(old, of: "Library/A")
            inFake()
            #expect((nas.folderTime("Library/A") != old) == isSeen, "\(what)")
        } else {
            try files.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(old) / 1_000)], ofItemAtPath: url("Library/A").path)
            #expect(try real.folderModificationTime(atPath: url("Library/A").path) == old)
            try onDisk()
            #expect((try real.folderModificationTime(atPath: url("Library/A").path) != old) == isSeen, "\(what)")
        }
    }
    try change("a new file", { nas.addFile("Library/A/b.jpg") }, {
        try Data("b".utf8).write(to: url("Library/A/b.jpg"))
    }, isSeen: true)
    try change("a renamed file", { nas.move("Library/A/b.jpg", to: "Library/A/c.jpg") }, {
        try files.moveItem(at: url("Library/A/b.jpg"), to: url("Library/A/c.jpg"))
    }, isSeen: true)
    try change("a deleted file", { nas.remove("Library/A/c.jpg") }, {
        try files.removeItem(at: url("Library/A/c.jpg"))
    }, isSeen: true)
    try change("a new folder", { nas.addFolders("Library/A/New") }, {
        try files.createDirectory(at: url("Library/A/New"), withIntermediateDirectories: false)
    }, isSeen: true)
    try change("a file that is overwritten in place", { nas.addFile("Library/A/a.jpg", content: "c") }, {
        let handle = try FileHandle(forWritingTo: url("Library/A/a.jpg"))
        try handle.write(contentsOf: Data("c".utf8))
        try handle.close()
    }, isSeen: false)
    try change("something deeper inside", { nas.addFile("Library/A/Inside/d.jpg") }, {
        try Data("d".utf8).write(to: url("Library/A/Inside/d.jpg"))
    }, isSeen: false)
}

/// What the real NAS showed (docs/benchmarks/folder-times.md): looking something up can give an answer from
/// before a change, and so can opening a photo in a folder that was away. What the app makes of it never does.
@Test func openingAFileOnTheFakeNASTellsWhatIsThereNow() throws {
    let nas = FakeNAS()
    let clock = FakeClock()
    nas.tellFolderTimes(by: clock)
    let (changed, gone, back) = ("Library/changed.jpg", "Library/gone.jpg", "Library/Trips/Rome/back.jpg")
    nas.addFolders("Library/Trips", "Library/Trips/Rome")
    for path in [changed, gone, back] { nas.addFile(path, size: 5) }
    for path in [changed, gone] { try nas.cacheLookup(of: path) }
    nas.remove(gone)
    nas.addFile(changed, size: 6)
    nas.move("Library/Trips", to: "Library/Away")
    try nas.cacheLookup(of: "Library/Trips")
    nas.move("Library/Away", to: "Library/Trips")

    func entry(_ path: String) throws -> FileEntry? { try nas.entry(atPath: testMountPath + "/" + path) }
    func opened(_ path: String) throws -> FileEntry? {
        try nas.openedEntry(atPath: testMountPath + "/" + path, onVolumeAt: testMountPath)
    }
    #expect(try entry(changed)?.fileSize == 5)
    #expect(try entry(gone) != nil)
    #expect(try entry(back) == nil)
    for folder in ["Library/Trips", "Library/Trips/Rome"] {
        #expect(throws: FileSystemError.notFound, "\(folder)") {
            _ = try nas.listDirectory(atPath: testMountPath + "/" + folder)
        }
    }
    #expect(try opened(changed)?.fileSize == 6)
    #expect(try opened(back)?.fileSize == 5)
    #expect(try entry(back) != nil, "the Mac knows by now that the folder is there")
    #expect(throws: FileSystemError.ioFailure(EAGAIN)) { _ = try opened(gone) }
    clock.advance(by: 31_300)
    #expect(try opened(gone) == nil)
    #expect(nas.hasClosedEverything)
}

/// The Mac opens such a folder without asking the NAS, except for the first time. Asked for more, it says that
/// it is gone.
@Test func aFolderThatIsGoneFromTheFakeNASIsGoneHoweverOftenItIsOpened() throws {
    let nas = FakeNAS()
    nas.addFolders("Library/Trips")
    nas.remove("Library/Trips")
    for name in ["Trips", "Trips", "Trips/a.jpg", "Trips"] {
        let path = testMountPath + "/Library/" + name
        #expect(try nas.openedEntry(atPath: path, onVolumeAt: testMountPath) == nil, "\(name)")
    }
    #expect(nas.hasClosedEverything)
}

/// Or a test could look at the truth without noticing.
@Test func theFakeNASRemembersNothingWithoutAClock() {
    #expect(throws: FakeNAS.NoClock.self) { try FakeNAS().cacheLookup(of: "Library") }
}

@Test func testFileSystemSatisfiesContract() throws {
    try assertFileSystemContract(FakeFixture.testFileSystem())
}

@Test func fakeNASSatisfiesContract() throws {
    try assertFileSystemContract(FakeFixture.nas())
}

@Test func appFakeFileSystemSatisfiesContract() throws {
    try assertFileSystemContract(FakeFixture.appFileSystem())
}
