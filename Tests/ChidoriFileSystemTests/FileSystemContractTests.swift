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
        try Data("hello".utf8).write(to: rootURL.appendingPathComponent("photo.JPG"))
        try Data().write(to: rootURL.appendingPathComponent("Album/nested.txt"))
        try FileManager.default.createSymbolicLink(
            at: rootURL.appendingPathComponent("link.jpg"),
            withDestinationURL: rootURL.appendingPathComponent("photo.JPG")
        )
    }

    var rootPath: String { rootURL.path }

    func tearDown() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private final class InMemoryFileSystem: FileSystem, @unchecked Sendable {
    private let entries: [String: [FileEntry]]
    private let filePaths: Set<String>

    init(entries: [String: [FileEntry]], filePaths: Set<String>) {
        self.entries = entries
        self.filePaths = filePaths
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        if let list = entries[path] {
            return list.sorted { $0.name < $1.name }
        }
        if filePaths.contains(path) {
            throw FileSystemError.notDirectory
        }
        throw FileSystemError.notFound
    }
}

private struct FakeFixture: FileSystemContractFixture {
    let fileSystem: any FileSystem
    let rootPath = "/fake-root"

    init() {
        let entries: [String: [FileEntry]] = [
            "/fake-root": [
                FileEntry(name: "Album", kind: .directory),
                FileEntry(name: "link.jpg", kind: .symlink),
                FileEntry(name: "photo.JPG", kind: .regularFile, fileSize: 5, modifiedAt: 1000),
            ],
            "/fake-root/Album": [
                FileEntry(name: "nested.txt", kind: .regularFile, fileSize: 0, modifiedAt: 2000),
            ],
        ]
        fileSystem = InMemoryFileSystem(
            entries: entries,
            filePaths: ["/fake-root/photo.JPG", "/fake-root/Album/nested.txt"]
        )
    }

    func tearDown() throws {}
}

private func assertFileSystemContract(_ fixture: any FileSystemContractFixture) throws {
    let entries = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath)
    #expect(entries.map(\.name) == ["Album", "link.jpg", "photo.JPG"])
    #expect(entries.map(\.kind) == [.directory, .symlink, .regularFile])

    let photo = try #require(entries.first(where: { $0.name == "photo.JPG" }))
    #expect(photo.fileSize == 5)
    #expect(photo.modifiedAt != nil)

    let link = try #require(entries.first(where: { $0.name == "link.jpg" }))
    #expect(link.kind == .symlink)

    let album = try #require(entries.first(where: { $0.name == "Album" }))
    #expect(album.kind == .directory)

    let nested = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/Album")
    #expect(nested.map(\.name) == ["nested.txt"])
    #expect(nested.first?.kind == .regularFile)
    #expect(nested.first?.fileSize == 0)
    #expect(nested.first?.modifiedAt != nil)

    #expect(throws: FileSystemError.notFound) {
        _ = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/missing")
    }
    #expect(throws: FileSystemError.notDirectory) {
        _ = try fixture.fileSystem.listDirectory(atPath: fixture.rootPath + "/photo.JPG")
    }
}

@Test func localFileSystemSatisfiesContract() throws {
    let fixture = try LocalFixture()
    defer { try? fixture.tearDown() }
    try assertFileSystemContract(fixture)
}

@Test func inMemoryFileSystemSatisfiesContract() throws {
    try assertFileSystemContract(FakeFixture())
}
