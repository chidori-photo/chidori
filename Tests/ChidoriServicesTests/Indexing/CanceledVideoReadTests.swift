// Covers videos that were being read during a pause, in
// features/indexing/index-jobs.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Stands for ffprobe on a slow NAS: the first read goes on until it is canceled.
/// Later ones succeed at once.
private final class SlowVideoDecoder: ImageDecoder, @unchecked Sendable {
    static let clip = Result {
        try VideoMetadata(
            captureDate: 222, width: 640, height: 480, durationMilliseconds: 3_000, codec: "h264"
        )
    }

    private let lock = NSLock()
    private var started = 0
    private var canceled = 0

    var startedCount: Int { lock.withLock { started } }
    /// Reads that ended because of their cancellation.
    var canceledCount: Int { lock.withLock { canceled } }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        throw ImageDecodingError.unreadable
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        let isFirst = lock.withLock {
            started += 1
            return started == 1
        }
        if isFirst {
            waitUntilCanceled(cancellation)
            if cancellation.isCanceled {
                lock.withLock { canceled += 1 }
            }
            throw CancellationError()
        }
        return try Self.clip.get()
    }
}

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct CanceledVideoReadTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let decoder = SlowVideoDecoder()
    private let timeLimit = ManualTimeLimit()
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            reader: NASReader(
                maxReads: 16,
                maxThreads: 64,
                afterTimeLimit: { [timeLimit] in timeLimit.schedule($0) }
            )
        )
    }

    @Test func pausingEndsTheReadAndResumingReadsTheVideoAgain() async throws {
        fileSystem.set(absolute("Library"), [file("clip.mkv")])
        let job = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await waitUntil { [decoder] in decoder.startedCount == 1 }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        try await waitUntil { [decoder] in decoder.canceledCount == 1 }
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try items().isEmpty)

        #expect(try await indexer.runNextJob()?.jobID == job.id)
        try expectClip()
    }

    @Test func stoppingACheckEndsTheReadAndTheNextOneReadsTheVideoAgain() async throws {
        fileSystem.set(absolute("Library"), [])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        fileSystem.set(absolute("Library"), [file("clip.mkv")])

        let check = Task { try await indexer.rescanFolder(catalog.root.id, policy: .scheduled) }
        try await waitUntil { [decoder] in decoder.startedCount == 1 }
        check.cancel()
        await #expect(throws: CancellationError.self) { try await check.value }
        try await waitUntil { [decoder] in decoder.canceledCount == 1 }
        #expect(try items().isEmpty)

        _ = try await indexer.rescanFolder(catalog.root.id, policy: .scheduled)
        try expectClip()
    }

    /// This one does count as a file that can't be read (decision 0016).
    @Test func timeLimitAlsoEndsTheRead() async throws {
        fileSystem.set(absolute("Library"), [file("clip.mkv")])
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await waitUntil { [decoder] in decoder.startedCount == 1 }
        timeLimit.pass()
        _ = try await run.value
        try await waitUntil { [decoder] in decoder.canceledCount == 1 }
        #expect(try items().map(\.kind) == [.unsupported])
    }

    private func items() throws -> [MediaItem] {
        try catalog.database.mediaItems(inFolder: catalog.root.id)
    }

    private func expectClip() throws {
        let items = try items()
        #expect(items.map(\.kind) == [.video])
        #expect(items.map(\.metadata) == [.video(try SlowVideoDecoder.clip.get())])
    }
}
