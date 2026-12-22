// Covers abandoning a job in features/indexing/index-jobs.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// The time limit only ends a test whose expected read never starts.
@Suite(.timeLimit(.minutes(1)))
struct AbandonJobTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let decoder = BlockingReads()
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
        fileSystem.set(absolute("Library"), [file("a.jpg")])
    }

    @Test func anotherFolderCanBeIndexedAfterAbandoningAPausedJob() async throws {
        let other = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID,
            parentID: catalog.root.id,
            path: try RelativePath("Library/Other"),
            indexState: .notIndexed
        )
        _ = try queueEverything(catalog)
        let run = Task { [indexer] in try await indexer.runNextJob() }
        await decoder.waitForRead(1)
        run.cancel()
        await decoder.open()
        await #expect(throws: CancellationError.self) { try await run.value }

        #expect(try await indexer.abandonJob())
        #expect(try catalog.database.activeIndexJob() == nil)
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .notIndexed })

        let next = try queueFolders(catalog, [other.id])
        #expect(try await indexer.runNextJob()?.jobID == next.id)
    }

    @Test func nothingHappensWithoutAJob() async throws {
        #expect(try await !indexer.abandonJob())
    }

    @Test func runningJobCannotBeAbandoned() async throws {
        let job = try queueEverything(catalog)
        let run = Task { [indexer] in try await indexer.runNextJob() }
        await decoder.waitForRead(1)

        await #expect(throws: CatalogError.indexJobAlreadyActive) {
            _ = try await indexer.abandonJob()
        }
        #expect(try catalog.database.activeIndexJob()?.status == .running)

        await decoder.open()
        #expect(try await run.value?.jobID == job.id)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    @Test func jobLeftRunningByACrashCanBeAbandoned() async throws {
        _ = try queueEverything(catalog)
        _ = try catalog.database.startNextIndexJob()

        #expect(try await indexer.abandonJob())
        #expect(try catalog.database.activeIndexJob() == nil)
        #expect(try catalog.database.folder(id: catalog.root.id)?.indexState == .notIndexed)
    }

    @Test func lateReadOfAnAbandonedJobChangesNothing() async throws {
        _ = try queueEverything(catalog)
        let run = Task { [indexer] in try await indexer.runNextJob() }
        await decoder.waitForRead(1)
        // What Pause will do once it no longer waits for the blocked read (#106).
        _ = try catalog.database.interruptActiveIndexJob()
        #expect(try await indexer.abandonJob())
        let next = try queueEverything(catalog)

        await decoder.release(1)
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try catalog.database.activeIndexJob() == next)
        #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    }
}
