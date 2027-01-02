// Covers features/thumbnails/thumbnail-service.feature: another photo takes a file's place while
// its thumbnail is being made.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// A service whose photo a test can replace while it is read.
private final class Setup: Sendable {
    let item: MediaItem
    let thumbnail: ThumbnailRequest
    let key: ThumbnailKey
    let stall = StalledReads()
    let store = TestFileStore()
    let generator: TestGenerator
    let service: ThumbnailService
    /// Which photo is in the file: the first one is 1, the next one 2 and so on.
    private let photo = TestCounter()

    init(maxConcurrentGenerations: Int = 8) throws {
        let item = try Self.item(1, "a.jpg")
        self.item = item
        _ = photo.increment()
        thumbnail = try request(itemID: 1, path: "a.jpg")
        key = try ChidoriServicesTests.key(for: thumbnail)
        generator = TestGenerator { [stall, photo] _, _ in
            // Read first and decoded afterwards, so the file can be replaced in between.
            let read = UInt8(photo.value)
            try stall.block()
            return jpeg(tag: read)
        }
        service = ThumbnailService(
            generator: generator,
            fileStore: store,
            cacheIndex: TestCacheIndex(),
            clock: FakeClock(10),
            budget: try budget(high: 1_000_000, low: 500_000),
            reader: NASReader(maxReads: maxConcurrentGenerations)
        )
    }

    static func item(_ id: Int64, _ name: String) throws -> MediaItem {
        try MediaItem(
            id: id, volumeID: 1, folderID: 1, kind: .photo, path: try RelativePath("Library/\(name)"),
            metadata: .photo(try PhotoMetadata()), fileSize: 100, modifiedAt: 1_000, dateAdded: 1_000,
            contentFingerprint: nil
        )
    }

    /// Another photo with the same size and time takes the file's place, and a check notices that.
    func replacePhoto() async {
        _ = photo.increment()
        await service.forgetThumbnail(of: item)
    }

    /// Asks for the thumbnail. The counter says whether that is done, so that a test that waits for
    /// a read that never comes goes on and fails.
    func ask() -> (task: Task<ThumbnailResult, any Error>, done: TestCounter) {
        let done = TestCounter()
        let task = Task { [service, thumbnail] in
            defer { _ = done.increment() }
            return try await service.requestThumbnail(for: thumbnail)
        }
        return (task, done)
    }

    var cached: Data? {
        get throws { try store.readThumbnail(for: key) }
    }
}

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct ThumbnailServiceReplacedTests {
    /// The second reading is only shown, and the one after it is kept again.
    @Test func aThumbnailWhoseFileWasReplacedWhileItWasMadeIsMadeOnceMore() async throws {
        let setup = try Setup()
        defer { setup.stall.open() }
        let asked = setup.ask()
        try await setup.stall.waitForBlocked(1)

        await setup.replacePhoto()
        setup.stall.letNewReadsPass()
        setup.stall.release(1)

        #expect(try await asked.task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == nil)
        #expect(setup.generator.calls().count == 2)

        #expect(try await setup.ask().task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == jpeg(tag: 2))
        #expect(setup.generator.calls().count == 3)
    }

    /// Twice is enough for one request, or files that change all the time would keep it going for ever.
    @Test func replacedAgainWhileItIsMadeOnceMoreItIsShownButNotKept() async throws {
        let setup = try Setup()
        defer { setup.stall.open() }
        let asked = setup.ask()
        try await setup.stall.waitForBlocked(1)
        await setup.replacePhoto()
        setup.stall.release(1)
        try await waitUntil { setup.stall.startedCount == 2 || asked.done.value == 1 }

        await setup.replacePhoto()
        setup.stall.letNewReadsPass()
        setup.stall.release(2)

        #expect(try await asked.task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == nil)
        #expect(setup.generator.calls().count == 2)

        #expect(try await setup.ask().task.value.data == jpeg(tag: 3))
        #expect(try setup.cached == jpeg(tag: 3))
    }

    /// The second reading may only bring the photo before the third one, so a later request doesn't wait for it.
    @Test func aRequestAfterYetAnotherReplacementDoesNotWaitForTheSecondReading() async throws {
        let setup = try Setup()
        defer { setup.stall.open() }
        let first = setup.ask()
        try await setup.stall.waitForBlocked(1)
        await setup.replacePhoto()
        setup.stall.release(1)
        try await waitUntil { setup.stall.startedCount == 2 || first.done.value == 1 }
        await setup.replacePhoto()

        setup.stall.letNewReadsPass()
        let later = setup.ask()
        // By then it has joined the second reading, or started one of its own.
        try await waitUntil { await setup.service.waitingRequestCount == 2 || later.done.value == 1 }
        setup.stall.release(2)

        #expect(try await later.task.value.data == jpeg(tag: 3))
        #expect(try await first.task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == jpeg(tag: 3))
    }

    /// It reads once, but nobody knows yet which item the file is now, so it isn't kept: it was asked
    /// for before the file was replaced.
    @Test func aPhotoThatWasReplacedBeforeItsTurnCameIsReadOnce() async throws {
        let setup = try Setup(maxConcurrentGenerations: 1)
        defer { setup.stall.open() }
        let other = Task { try await setup.service.requestThumbnail(for: request(itemID: 2, path: "b.jpg")) }
        try await setup.stall.waitForBlocked(1)
        let asked = setup.ask()
        try await waitUntil { await setup.service.queuedJobCount == 1 }

        await setup.replacePhoto()
        setup.stall.letNewReadsPass()
        setup.stall.release(1)

        #expect(try await asked.task.value.data == jpeg(tag: 2))
        _ = try await other.value
        #expect(try setup.cached == nil)
        #expect(setup.generator.calls().count == 2)

        #expect(try await setup.ask().task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == jpeg(tag: 2))
    }

    /// A check forgets the pictures before it saves that the labeled photo is gone and that the file is another
    /// one's. Whatever is read for the labeled one from then on may show that other photo.
    @Test(arguments: [false, true])
    func aLabeledPhotoThatGoesMissingWhileItsThumbnailIsMadeDoesNotGetTheNewOne(
        isWaitingForItsTurn: Bool
    ) async throws {
        let stall = StalledReads()
        defer { stall.open() }
        let twins = try await TwinLibrary("ac", labels: ["a": .red, "c": .blue])
        let library = twins.library
        let (nas, path) = (library.nas, twins.path("a"))
        let thumbnails = ThumbnailService(
            generator: TestGenerator { absolute, _ in
                let read = nas.content(String(absolute.dropFirst(testMountPath.count + 1)))?.asciiValue ?? 0
                try stall.block()
                return jpeg(tag: read)
            } openedFile: { nas.seenFile(String($0.dropFirst(testMountPath.count + 1))) },
            fileSystem: nas,
            fileStore: TestFileStore(),
            cacheIndex: TestCacheIndex(),
            clock: FakeClock(),
            budget: try budget(high: 1_000_000, low: 500_000),
            reader: NASReader(maxReads: 1)
        )
        // Holds the only read, so that the labeled photo's thumbnail has to wait for its turn.
        var other: Task<ThumbnailResult, any Error>?
        if isWaitingForItsTurn {
            other = Task { try await thumbnails.requestThumbnail(for: request(itemID: 99, path: "b.jpg")) }
            try await stall.waitForBlocked(1)
        }
        let wanted = try await ThumbnailRequestBuilder(
            store: library.catalog.database,
            mountResolver: FakeMountResolver(path: testMountPath, of: library.catalog.identity)
        ).makeRequest(for: library.item(path))
        let asked = Task { try await thumbnails.requestThumbnail(for: wanted) }
        if isWaitingForItsTurn {
            try await waitUntil { await thumbnails.queuedJobCount == 1 }
        } else {
            try await stall.waitForBlocked(1)
        }

        nas.remove(path)
        nas.addTwin(path, "b")
        nas.remove(twins.path("c"))
        let indexer = makeIndexer(
            catalog: library.catalog, fileSystem: nas, decoder: nas.decoder, connection: nas,
            contentHasher: nas, clock: library.clock,
            forgetPictures: { item in
                await thumbnails.forgetThumbnail(of: item)
                // The thumbnail is made now, before the check saves what it found.
                stall.open()
                _ = await asked.result
            }
        )
        // It looks for `c` in the places of its twins, and reads the file in the place of `a`.
        var rescan = ScheduledRescan(ofFolders: [try library.folder("Library/c").id])
        try await indexer.rescanScheduledFolders(&rescan)
        let missing = try #require(try library.items(path).first { $0.isMissing })
        try #require(missing.id == wanted.itemID)
        _ = try await other?.value

        // Whoever waited is shown what is in the file.
        #expect(try await asked.value.data == jpeg(tag: UInt8(ascii: "b")))
        #expect(try await thumbnails.cachedThumbnail(for: missing) == nil)
    }
}
