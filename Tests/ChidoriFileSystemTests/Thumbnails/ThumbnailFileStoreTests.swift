import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriServices
import ChidoriFileSystem

private func validJPEG() throws -> Data {
    guard let context = CGContext(
        data: nil,
        width: 7,
        height: 5,
        bitsPerComponent: 8,
        bytesPerRow: 28,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let image = context.makeImage() else {
        throw ThumbnailCacheError.invalidEntry
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        data,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw ThumbnailCacheError.storageFailure
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw ThumbnailCacheError.storageFailure
    }
    return data as Data
}

private func fileStoreKey(_ name: String) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: .current,
        volumeID: 1,
        path: try RelativePath("Library/Photos/\(name).jpg"),
        fileSize: 100,
        modifiedAt: 1_000,
        editVersion: 0
    )
}

private final class FakeThumbnailFileStore: ThumbnailFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = files[key.relativePath] else {
            return nil
        }
        guard LocalThumbnailFileStore.isValidJPEG(data) else {
            files.removeValue(forKey: key.relativePath)
            return nil
        }
        return data
    }

    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
        guard LocalThumbnailFileStore.isValidJPEG(data) else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        files[key.relativePath] = data
        lock.unlock()
    }

    func removeThumbnail(for key: ThumbnailKey) throws {
        lock.lock()
        files.removeValue(forKey: key.relativePath)
        lock.unlock()
    }

    func overwriteRaw(_ data: Data, for key: ThumbnailKey) {
        lock.lock()
        files[key.relativePath] = data
        lock.unlock()
    }

    func rawData(for key: ThumbnailKey) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return files[key.relativePath]
    }
}

private protocol ThumbnailFileStoreFixture {
    var store: any ThumbnailFileStore { get }
    var rootURL: URL { get }
    func overwriteRaw(_ data: Data, for key: ThumbnailKey)
    func rawExists(for key: ThumbnailKey) -> Bool
    func tearDown()
}

private struct LocalFileStoreFixture: ThumbnailFileStoreFixture {
    let rootURL: URL
    let store: any ThumbnailFileStore

    init() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-thumbs-\(UUID().uuidString)", isDirectory: true)
        store = LocalThumbnailFileStore(rootURL: rootURL)
    }

    func overwriteRaw(_ data: Data, for key: ThumbnailKey) {
        let url = rootURL.appendingPathComponent(key.relativePath)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url)
    }

    func rawExists(for key: ThumbnailKey) -> Bool {
        FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent(key.relativePath).path
        )
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct FakeFileStoreFixture: ThumbnailFileStoreFixture {
    let fake = FakeThumbnailFileStore()
    let rootURL = URL(fileURLWithPath: "/fake-thumbnail-cache")
    var store: any ThumbnailFileStore { fake }

    func overwriteRaw(_ data: Data, for key: ThumbnailKey) {
        fake.overwriteRaw(data, for: key)
    }

    func rawExists(for key: ThumbnailKey) -> Bool {
        fake.rawData(for: key) != nil
    }

    func tearDown() {}
}

private func assertThumbnailFileStoreContract(_ fixture: any ThumbnailFileStoreFixture) throws {
    let key = try fileStoreKey("one")
    let jpeg = try validJPEG()

    #expect(try fixture.store.readThumbnail(for: key) == nil)
    #expect(throws: ThumbnailCacheError.invalidEntry) {
        try fixture.store.writeThumbnail(Data([0x01, 0x02, 0x03]), for: key)
    }
    #expect(try fixture.store.readThumbnail(for: key) == nil)
    try fixture.store.writeThumbnail(jpeg, for: key)
    #expect(try fixture.store.readThumbnail(for: key) == jpeg)
    #expect(fixture.rawExists(for: key))
    if fixture is LocalFileStoreFixture {
        let path = fixture.rootURL.appendingPathComponent(key.relativePath)
        #expect(FileManager.default.fileExists(atPath: path.path))
    }

    fixture.overwriteRaw(Data([0x01, 0x02, 0x03]), for: key)
    #expect(try fixture.store.readThumbnail(for: key) == nil)
    #expect(!fixture.rawExists(for: key))

    fixture.overwriteRaw(Data(), for: key)
    #expect(try fixture.store.readThumbnail(for: key) == nil)
    #expect(!fixture.rawExists(for: key))

    // A file starting with a JPEG signature but missing its EOI is corrupt.
    fixture.overwriteRaw(Data([0xFF, 0xD8, 0xFF, 0xE0]), for: key)
    #expect(try fixture.store.readThumbnail(for: key) == nil)
    #expect(!fixture.rawExists(for: key))

    try fixture.store.removeThumbnail(for: key)
    try fixture.store.removeThumbnail(for: key)
    #expect(try fixture.store.readThumbnail(for: key) == nil)
}

@Test func localThumbnailFileStoreSatisfiesContract() throws {
    let fixture = try LocalFileStoreFixture()
    defer { fixture.tearDown() }
    try assertThumbnailFileStoreContract(fixture)
}

@Test func fakeThumbnailFileStoreSatisfiesContract() throws {
    try assertThumbnailFileStoreContract(FakeFileStoreFixture())
}

private func structurallyValidJPEG(size: Int) -> Data {
    precondition(size >= 5)
    var data = Data([0xFF, 0xD8, 0xFF])
    data.append(Data(repeating: 0x00, count: size - 5))
    data.append(Data([0xFF, 0xD9]))
    return data
}

@Test func localThumbnailFileStoreRejectsOversizedFilesAndWrites() throws {
    let fixture = try LocalFileStoreFixture()
    defer { fixture.tearDown() }
    let key = try fileStoreKey("oversized")
    let maximum = LocalThumbnailFileStore.maxThumbnailBytes
    let huge = structurallyValidJPEG(size: maximum + 1)
    #expect(huge.count == maximum + 1)
    #expect(throws: ThumbnailCacheError.invalidEntry) {
        try fixture.store.writeThumbnail(huge, for: key)
    }
    fixture.overwriteRaw(huge, for: key)
    #expect(try fixture.store.readThumbnail(for: key) == nil)
    #expect(!fixture.rawExists(for: key))

    let boundary = structurallyValidJPEG(size: maximum)
    #expect(boundary.count == maximum)
    try fixture.store.writeThumbnail(boundary, for: key)
    #expect(try fixture.store.readThumbnail(for: key) == boundary)
}

@Test func localThumbnailFileStoreWritesShardedPathAtomically() throws {
    let fixture = try LocalFileStoreFixture()
    defer { fixture.tearDown() }
    let key = try fileStoreKey("sharded")
    let jpeg = try validJPEG()
    try fixture.store.writeThumbnail(jpeg, for: key)

    let expected = fixture.rootURL.appendingPathComponent(key.relativePath)
    #expect(FileManager.default.fileExists(atPath: expected.path))
    let first = String(key.hex.prefix(2))
    let second = String(key.hex.dropFirst(2).prefix(2))
    #expect(expected.path.hasSuffix("/thumbs/\(first)/\(second)/\(key.hex).jpg"))
    let siblings = try FileManager.default.contentsOfDirectory(
        atPath: expected.deletingLastPathComponent().path
    )
    #expect(siblings == ["\(key.hex).jpg"])
}
