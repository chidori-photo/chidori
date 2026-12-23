// Covers listings in features/indexing/entry-classification.feature and lookups
// in features/indexing/missing-files-and-folders.feature and
// features/indexing/folder-rescan.feature.
import Darwin
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import ChidoriFileSystem

private protocol FileSystemContractFixture {
    var fileSystem: any FileSystem { get }
    var rootPath: String { get }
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

    func tearDown() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private final class InMemoryFileSystem: FileSystem, @unchecked Sendable {
    private let entries: [String: [FileEntry]]
    private let nonDirectoryPaths: Set<String>

    init(entries: [String: [FileEntry]], nonDirectoryPaths: Set<String>) {
        self.entries = entries
        self.nonDirectoryPaths = nonDirectoryPaths
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        if let list = entries[path] {
            return list.sorted { $0.name < $1.name }
        }
        if nonDirectoryPaths.contains(path) {
            throw FileSystemError.notDirectory
        }
        throw FileSystemError.notFound
    }

    func entry(atPath path: String) throws -> FileEntry? {
        let slash = path.lastIndex(of: "/") ?? path.startIndex
        let parent = String(path[..<slash])
        guard !nonDirectoryPaths.contains(parent) else {
            throw FileSystemError.notDirectory
        }
        let name = path[path.index(after: slash)...]
        return entries[parent]?.first { $0.name == name }
    }

    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }
}

private struct FakeFixture: FileSystemContractFixture {
    let fileSystem: any FileSystem
    let rootPath = "/fake-root"

    init() {
        // Deliberately unsorted; the contract verifies adapters sort by name.
        let entries: [String: [FileEntry]] = [
            "/fake-root": [
                FileEntry(name: "photo.JPG", kind: .regularFile, fileSize: 5, modifiedAt: photoModifiedAt),
                FileEntry(name: "linkdir", kind: .symlink),
                FileEntry(name: "Album", kind: .directory),
                FileEntry(name: "pipe", kind: .other),
                FileEntry(name: "link.jpg", kind: .symlink),
                FileEntry(name: "Empty", kind: .directory),
            ],
            "/fake-root/Album": [
                FileEntry(name: "nested.txt", kind: .regularFile, fileSize: 0, modifiedAt: nestedModifiedAt),
            ],
            "/fake-root/Empty": [],
        ]
        fileSystem = InMemoryFileSystem(
            entries: entries,
            nonDirectoryPaths: [
                "/fake-root/photo.JPG",
                "/fake-root/Album/nested.txt",
                "/fake-root/link.jpg",
                "/fake-root/linkdir",
            ]
        )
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

@Test func localEntryAndListingRoundFractionalModificationTimesAlike() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-fs-fraction-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("photo.jpg")
    try Data("hello".utf8).write(to: url)
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1000.5005)],
        ofItemAtPath: url.path
    )
    let fileSystem = LocalFileSystem()
    let listed = try #require(try fileSystem.listDirectory(atPath: root.path).first)
    let lookedUp = try #require(try fileSystem.entry(atPath: url.path))
    #expect(lookedUp.fileSize == listed.fileSize)
    #expect(lookedUp.modifiedAt == listed.modifiedAt)
}

@Test func localFileSystemSatisfiesContract() throws {
    let fixture = try LocalFixture()
    defer { try? fixture.tearDown() }
    try assertFileSystemContract(fixture)
}

@Test func inMemoryFileSystemSatisfiesContract() throws {
    try assertFileSystemContract(FakeFixture())
}
