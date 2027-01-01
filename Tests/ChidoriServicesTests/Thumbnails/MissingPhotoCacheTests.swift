// Scenarios: features/thumbnails/missing-photos.feature (@services, @persistence)
import Foundation
import GRDB
import OSLog
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// A photo that is gone, whose file had the name and details of `wanted`.
private func missingItem(of wanted: ThumbnailRequest) throws -> MediaItem {
    try MediaItem(
        id: wanted.itemID, volumeID: wanted.volumeID, folderID: 1, kind: .photo, path: wanted.relativePath,
        metadata: .photo(PhotoMetadata()), fileSize: wanted.fileSize, modifiedAt: wanted.modifiedAt,
        dateAdded: 1, contentFingerprint: nil, isMissing: true)
}

/// A cache, and the files on the NAS that its thumbnails are made of. Each thumbnail made has
/// the next number.
private struct Cache {
    let generator: TestGenerator
    let store: TestFileStore
    let index: any ThumbnailCacheIndex
    let files = TestFileSystem()
    let service: ThumbnailService

    init(
        index: any ThumbnailCacheIndex = TestCacheIndex(), store: TestFileStore = TestFileStore(),
        checksFiles: Bool = true
    ) throws {
        (self.index, self.store) = (index, store)
        let count = TestCounter()
        generator = TestGenerator { _, _ in jpeg(tag: UInt8(count.increment())) }
        service = ThumbnailService(
            generator: generator, fileSystem: checksFiles ? files : nil, fileStore: store, cacheIndex: index, clock: FakeClock(),
            budget: try budget(high: 1_000_000, low: 500_000))
    }

    /// Puts a file with the name that `request` gives all photos of these tests on the NAS.
    func put(fileSize: Int64 = 100, modifiedAt: Int64? = 1_000) {
        files.set("/Volumes/library", [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: fileSize, modifiedAt: modifiedAt),
        ])
    }
}

@Test func aMissingPhotoHasTheThumbnailThatWasMadeOfIt() async throws {
    let cache = try Cache()
    cache.put()
    let photo = try request(itemID: 1, path: "a.jpg")
    let made = try await cache.service.requestThumbnail(for: photo)
    cache.files.set("/Volumes/library", [])

    for _ in 1...2 {
        #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo))?.data == made.data)
    }
    #expect(try index(cache, photo) == 1)
    #expect(cache.generator.calls().count == 1)
}

/// The item that the entry in the cache belongs to.
private func index(_ cache: Cache, _ photo: ThumbnailRequest) throws -> Int64? {
    try cache.index.entry(for: key(for: photo))?.itemID
}

/// Both have the same place, size and time, and so the same key (decision 0012).
@Test func aMissingPhotoNeitherGetsNorRemovesTheThumbnailOfItsTwin() async throws {
    let cache = try Cache()
    cache.put()
    let old = try request(itemID: 1, path: "a.jpg")
    let new = try request(itemID: 2, path: "a.jpg")
    _ = try await cache.service.requestThumbnail(for: old)
    let made = try await cache.service.requestThumbnail(for: new)

    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: old)) == nil)
    let again = try await cache.service.requestThumbnail(for: new)
    #expect(again.data == made.data && again.cacheHit)
    #expect(try index(cache, new) == 2)
    #expect(cache.generator.calls().count == 2)
}

/// The cache lost its index, so nobody knows whose thumbnail the file is.
@Test func aMissingPhotoDoesNotTakeAThumbnailOfUnknownOrigin() async throws {
    let cache = try Cache()
    let photo = try request(itemID: 1, path: "a.jpg")
    try cache.store.writeThumbnail(jpeg(tag: 9), for: key(for: photo))

    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo)) == nil)
    #expect(cache.store.contains(try key(for: photo)))
    #expect(try index(cache, photo) == nil)

    // A present one takes it, and the index gets an entry again.
    #expect(try await cache.service.requestThumbnail(for: photo).data == jpeg(tag: 9))
    #expect(try index(cache, photo) == 1)
    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo)) == nil)
}

@Test func withoutALookAtTheFileNobodyKnowsWhoseThumbnailItIs() async throws {
    let cache = try Cache(checksFiles: false)
    let photo = try request(itemID: 1, path: "a.jpg")
    _ = try await cache.service.requestThumbnail(for: photo)
    #expect(try index(cache, photo) == 1)
    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo)) == nil)
}

/// The thumbnail in it was made after another photo took the name, and before a check noticed.
@Test func aMissingPhotoDoesNotGetAThumbnailFromTheLastRelease() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-last-release-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(SelfRepairingThumbnailCacheIndex.fileName)
    let photo = try request(itemID: 1, path: "a.jpg")
    let old = try DatabaseQueue(path: file.path)
    // Version 0.1.9 has these two migrations.
    try ThumbnailCacheDatabase.migrator.migrate(old, upTo: "thumbnail_cache_v2_total")
    try await old.write { db in
        try db.execute(
            sql: "INSERT INTO thumbnail_cache VALUES (?, 1, 1, 'jpeg-baseline', 512, ?, 1, 0, 9, 10)",
            arguments: [try key(for: photo).hex, Int64(bitPattern: 0.8.bitPattern)])
    }
    try old.close()
    let store = TestFileStore()
    try store.writeThumbnail(jpeg(tag: 9), for: key(for: photo))

    let index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in
        Issue.record("replaced a good index")
    }
    let cache = try Cache(index: index, store: store)
    cache.put()
    let lookups = TestCounter()
    cache.files.setBeforeEntry { _ in _ = lookups.increment() }
    #expect(try index.totalBytes() == 9)
    for _ in 1...2 {
        let shown = try await cache.service.requestThumbnail(for: photo)
        #expect(shown.data == jpeg(tag: 9) && shown.cacheHit)
        #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo)) == nil)
    }
    #expect(lookups.value == 0 && cache.generator.calls().isEmpty, "nothing is read from the NAS")

    // The cache needed the space, and the thumbnail is made again.
    try index.remove(keys: [key(for: photo)]) { try store.removeThumbnail(for: $0) }
    let made = try await cache.service.requestThumbnail(for: photo)
    #expect(lookups.value == 1)
    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo))?.data == made.data)
    #expect(lookups.value == 1)
}

/// The size and the modification time of the file that is there, unlike those in the catalog.
@Test(arguments: [
    (200, 1_000, .anotherFile(.init(size: 200, modifiedAt: 1_000))),
    (100, 9_000, .anotherFile(.init(size: 100, modifiedAt: 9_000))), (100, nil, .unclear),
] as [(Int64, Int64?, PictureSource)])
func theThumbnailOfAnotherPhotoIsShownButNotKept(
    fileSize: Int64, modifiedAt: Int64?, source: PictureSource
) async throws {
    let cache = try Cache()
    cache.put(fileSize: fileSize, modifiedAt: modifiedAt)
    let photo = try request(itemID: 1, path: "a.jpg")
    let shown = try await cache.service.requestThumbnail(for: photo)
    // Another file is read twice, and the second picture counts (`PictureSource.reading`).
    #expect(shown.data == jpeg(tag: source == .unclear ? 1 : 2) && shown.source == source)

    // The next check finds out that the photo itself is gone.
    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo)) == nil)
    #expect(!cache.store.contains(try key(for: photo)))
}

@Test func aFileThatIsGoneOnceItWasReadLeavesNoThumbnail() async throws {
    let cache = try Cache()
    let photo = try request(itemID: 1, path: "a.jpg")
    let shown = try await cache.service.requestThumbnail(for: photo)
    #expect(shown.data == jpeg(tag: 1) && shown.source == .anotherFile(nil))
    #expect(!cache.store.contains(try key(for: photo)))
}

/// Only whole seconds count, as for a check of the folder.
@Test func aSmallDifferenceInTimeIsTheSamePhoto() async throws {
    let cache = try Cache()
    cache.put(modifiedAt: 1_900)
    let photo = try request(itemID: 1, path: "a.jpg")
    #expect(try await cache.service.requestThumbnail(for: photo).source == .knownFile)
    #expect(try await cache.service.cachedThumbnail(for: missingItem(of: photo))?.data == jpeg(tag: 1))
}

/// Each time the photo is shown, it is read again. Only the log can say why.
@Test func aFailedLookupIsLoggedWithoutThePath() async throws {
    let cache = try Cache()
    // Looking up a name in something that isn't a folder fails.
    cache.files.set("/Volumes", [FileEntry(name: "library", kind: .regularFile)])
    let photo = try request(itemID: 1, path: "secret-name.jpg")
    let start = Date.now
    let shown = try await cache.service.requestThumbnail(for: photo)
    #expect(shown.data == jpeg(tag: 1) && shown.source == .unclear)
    #expect(!cache.store.contains(try key(for: photo)))

    let hex = try key(for: photo).hex
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let messages = try store.getEntries(
        at: store.position(date: start),
        matching: NSPredicate(format: "subsystem == 'photo.chidori' AND category == 'thumbnails'")
    ).map(\.composedMessage).filter { $0.contains(hex) }
    // Not how many: on a busy Mac, the log had the one message of the one attempt twice.
    #expect(cache.generator.calls().count == 1)
    #expect(!messages.isEmpty)
    #expect(messages.allSatisfy { $0.contains("notDirectory") && !$0.contains("secret-name") }, "\(messages)")
}

// MARK: - While the Mac still says what was there before

/// A photo that the catalog knows with 100 bytes, on a NAS whose answers the Mac remembers for a while
/// (docs/benchmarks/folder-times.md). Its pictures show what is in the file when they are made.
private struct RememberedPhoto {
    private static let path = "Library/a.jpg"

    let request: ThumbnailRequest
    let nas = FakeNAS()
    let thumbnails: ThumbnailService

    init(_ kind: MediaKind) throws {
        request = try ThumbnailRequest(
            itemID: 1, kind: kind, absolutePath: testMountPath + "/" + Self.path, mountPath: testMountPath,
            volumeID: 1, relativePath: RelativePath(Self.path), fileSize: 100, modifiedAt: 1_000, editVersion: 0)
        nas.tellFolderTimes(by: FakeClock())
        thumbnails = try makeThumbnails(nas)
    }

    func putKnown() { nas.addFile(Self.path, size: 100, modified: 1_000, content: "a") }
    func putOther() { nas.addFile(Self.path, size: 200, modified: 2_000, content: "b") }
    /// As after a listing of its folder.
    func remember() throws { try nas.cacheLookup(of: Self.path) }
}

@Test(arguments: [MediaKind.photo, .video])
func theThumbnailOfAnotherPhotoIsNotKeptAlthoughTheMacStillSaysTheOldSize(kind: MediaKind) async throws {
    let photo = try RememberedPhoto(kind)
    photo.putKnown()
    try photo.remember()
    photo.putOther()

    let shown = try await photo.thumbnails.requestThumbnail(for: photo.request)

    #expect(shown.data == jpeg(tag: UInt8(ascii: "b")))
    #expect(shown.source == .anotherFile(.init(size: 200, modifiedAt: 2_000)))
    // The photo says itself which file it is. A video is read once more, and its file is opened each time.
    #expect(photo.nas.lookups.count == (kind == .photo ? 0 : 2))
    #expect(photo.nas.hasClosedEverything)
    // The next check finds out that the photo itself is gone.
    #expect(try await photo.thumbnails.cachedThumbnail(for: missingItem(of: photo.request)) == nil)
}

/// The other way round: the photo is back after another one was there for a moment.
@Test(arguments: [MediaKind.photo, .video])
func aPhotoThatIsBackIsKnownAlthoughTheMacStillSaysTheSizeOfAnother(kind: MediaKind) async throws {
    let photo = try RememberedPhoto(kind)
    photo.putOther()
    try photo.remember()
    photo.putKnown()

    let shown = try await photo.thumbnails.requestThumbnail(for: photo.request)

    #expect(shown.source == .knownFile)
    #expect(photo.nas.lookups.count == (kind == .photo ? 0 : 1))
    #expect(try await photo.thumbnails.cachedThumbnail(for: missingItem(of: photo.request))?.data
        == jpeg(tag: UInt8(ascii: "a")))
}

/// The folder of a video was away for a moment, and the Mac still says that nothing is there. So the video can only
/// be opened one name after the other, from the folder on where the volume is mounted.
@Test func theThumbnailOfAVideoIsKeptAlthoughTheMacStillSaysThatItsFolderIsGone() async throws {
    let video = try RememberedPhoto(.video)
    video.nas.remove("Library")
    try video.nas.cacheLookup(of: "Library")
    video.nas.addFolders("Library")
    video.putKnown()

    let shown = try await video.thumbnails.requestThumbnail(for: video.request)

    #expect(shown.source == .knownFile)
    #expect(video.nas.hasClosedEverything)
    #expect(try await video.thumbnails.cachedThumbnail(for: missingItem(of: video.request)) != nil)
}

// MARK: - On the Mac's own disk

/// That one is mounted at "/", and not in a folder of its own. The video is gone right after its thumbnail was
/// made, so nobody knows which one it was of. But it is sure that it is gone, so its folder is checked.
@Test func aVideoOnTheMacsOwnDiskThatIsGoneAfterItsThumbnailWasMadeCountsAsAnotherFile() async throws {
    let created = FileManager.default.temporaryDirectory.appendingPathComponent("chidori-own-disk-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: created) }
    // Without links such as /var, because a link in the path isn't a folder.
    let folder = try #require(created.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
    try Data("a".utf8).write(to: created.appendingPathComponent("a.mov"))
    let database = try CatalogDatabase(path: ":memory:")
    let library = try database.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath(String(folder.dropFirst()))
    ))
    let video = try MediaItem(
        id: 1, volumeID: library.volumeID, folderID: library.id, kind: .video,
        path: RelativePath(String(folder.dropFirst()) + "/a.mov"),
        metadata: .video(VideoMetadata(durationMilliseconds: 1_000)), fileSize: 1, modifiedAt: 1_000,
        dateAdded: 1, contentFingerprint: nil)
    let request = try await ThumbnailRequestBuilder(
        store: database, mountResolver: FakeMountResolver(path: "/")
    ).makeRequest(for: video)
    let service = ThumbnailService(
        generator: TestGenerator { path, _ in
            try FileManager.default.removeItem(atPath: path)
            return jpeg(tag: 1)
        },
        fileSystem: LocalFileSystem(), fileStore: TestFileStore(), cacheIndex: TestCacheIndex(), clock: FakeClock(),
        budget: try budget(high: 1_000_000, low: 500_000))

    let shown = try await service.requestThumbnail(for: request)

    #expect(shown.data == jpeg(tag: 1))
    #expect(shown.source == .anotherFile(nil))
}
