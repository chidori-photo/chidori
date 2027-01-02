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
    @Test func aThumbnailWhoseFileWasReplacedWhileItWasMadeIsMadeOnceMore() async throws {
        let setup = try Setup()
        defer { setup.stall.open() }
        let asked = setup.ask()
        try await setup.stall.waitForBlocked(1)

        await setup.replacePhoto()
        setup.stall.letNewReadsPass()
        setup.stall.release(1)

        #expect(try await asked.task.value.data == jpeg(tag: 2))
        #expect(try setup.cached == jpeg(tag: 2))
        #expect(setup.generator.calls().count == 2)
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

    /// It notes what it reads when it reads, not when it is asked for.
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
        #expect(try setup.cached == jpeg(tag: 2))
        #expect(setup.generator.calls().count == 2)
    }
}
