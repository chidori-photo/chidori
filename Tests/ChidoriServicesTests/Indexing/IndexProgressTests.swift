// Covers the job's progress in features/indexing/indexing-flow.feature and features/app/dock-icon.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct IndexProgressTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()

    init() throws {
        catalog = try makeCatalog()
    }

    @Test func progressGrowsInsideAFolderAndWithNewFolders() async throws {
        fileSystem.set(absolute("Library"), [
            directory("Trip"), file("a.jpg"), file("b.jpg"), file("notes.txt"), file("z.jpg"),
        ])
        fileSystem.set(absolute("Library/Trip"), [file("c.jpg")])
        // Only the last photo of the root and the one in Trip wait.
        let stall = StalledReads(blocks: { $0.hasSuffix("z.jpg") || $0.hasSuffix("c.jpg") })
        defer { stall.open() }
        let indexer = makeIndexer(
            catalog: catalog, fileSystem: fileSystem, decoder: stall.decoder, batchSize: 1
        )
        _ = try queueEverything(catalog)
        #expect(indexer.progress == nil)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        try await untilProgress(of: indexer, is: IndexProgress(
            finishedFolderCount: 0, foundFolderCount: 1, mediaCount: 2, readingFolderIDs: [catalog.root.id],
            readingFolder: catalog.root.path
        ))
        stall.release(1)
        try await stall.waitForRead(2)
        let trip = try #require(try catalog.database.folders().last)
        try await untilProgress(of: indexer, is: IndexProgress(
            finishedFolderCount: 1, foundFolderCount: 2, mediaCount: 3, readingFolderIDs: [trip.id, catalog.root.id],
            readingFolder: trip.path
        ))
        stall.open()
        let report = try #require(try await run.value)
        #expect(report.processedFolderCount == 2)
        #expect(report.indexed?.photoAndVideoCount == 4)
        #expect(report.indexedMediaCount == 5)
        #expect(indexer.progress == nil)
    }

    @Test func aFolderThatCannotBeReadCountsAsDone() async throws {
        fileSystem.set(absolute("Library"), [directory("Bad"), directory("Good")])
        fileSystem.fail(absolute("Library/Bad"), .permissionDenied)
        fileSystem.set(absolute("Library/Good"), [file("c.jpg")])
        let stall = StalledReads()
        defer { stall.open() }
        let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        let good = try #require(try catalog.database.folders().last)
        #expect(indexer.progress == IndexProgress(
            finishedFolderCount: 2, foundFolderCount: 3, finishedShare: 0.5, mediaCount: 0,
            readingFolderIDs: [good.id, catalog.root.id], readingFolder: good.path
        ))
        stall.open()
        #expect(try await run.value?.processedFolderCount == 2)
    }

    /// Once the first of two folders is done with its many subfolders, half is done, not
    /// nearly all.
    @Test func subfoldersShareThePartOfTheirFolder() async throws {
        fileSystem.set(absolute("Library"), [directory("A"), directory("B")])
        fileSystem.set(absolute("Library/A"), (1...8).map { directory("\($0)") })
        for number in 1...8 {
            fileSystem.set(absolute("Library/A/\(number)"), [file("a.jpg")])
        }
        fileSystem.set(absolute("Library/B"), [file("b.jpg")])
        let stall = StalledReads()
        defer { stall.open() }
        let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        var shares: [Double] = []
        for read in 1...9 {
            try await stall.waitForBlocked(1)
            shares.append(try #require(indexer.progress?.finishedShare))
            stall.release(read)
        }
        _ = try await run.value
        #expect(shares == (0...8).map { Double($0) / 16 })
    }

    @Test func aPausedJobHasNoProgress() async throws {
        fileSystem.set(absolute("Library"), [file("a.jpg")])
        let stall = StalledReads()
        defer { stall.open() }
        let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: stall.decoder)
        _ = try queueEverything(catalog)

        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        #expect(indexer.progress != nil)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(indexer.progress == nil)

        stall.letNewReadsPass()
        #expect(try await indexer.runNextJob()?.indexed?.photoAndVideoCount == 1)
    }

    @Test func theReportOfAResumedJobIsAboutAllOfIt() async throws {
        fileSystem.set(absolute("Library"), [directory("Travel"), directory("Work")])
        fileSystem.set(absolute("Library/Travel"), [directory("Rome"), file("a.jpg"), file("notes.txt")])
        fileSystem.set(absolute("Library/Travel/Rome"), [file("b.jpg"), file("c.jpg")])
        let stall = StalledReads(blocks: { $0.hasSuffix("b.jpg") })
        defer { stall.open() }
        let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: stall.decoder)
        let travel = try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID, parentID: catalog.root.id,
            path: try RelativePath("Library/Travel"), otherName: nil, foundBy: .other)
        _ = try queueFolders(catalog, [travel.id])
        let run = Task { try await indexer.runNextJob() }
        try await stall.waitForBlocked(1)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        stall.letNewReadsPass()

        let report = try #require(try await indexer.runNextJob())
        #expect(report.processedFolderCount == 1)
        #expect(report.indexed == IndexedFolders(
            names: ["Travel"], hasSubfolders: true, left: .folders, folderCount: 2, photoAndVideoCount: 3))
    }

    /// Storing a read file happens a moment after its read ended.
    private func untilProgress(of indexer: CatalogIndexer, is expected: IndexProgress) async throws {
        let deadline = ContinuousClock.now + hangLimit
        while indexer.progress != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(indexer.progress == expected)
    }
}
