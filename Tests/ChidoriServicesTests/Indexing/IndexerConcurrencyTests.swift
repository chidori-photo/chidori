// Covers features/indexing/catalog-indexer.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func metadataDecodingUsesBoundedConcurrencyAndPreservesItemOrder() async throws {
    let fileNames = (0..<12).map { String(format: "photo%02d.jpg", $0) }

    func run(concurrency: Int) async throws -> (items: [MediaItem], batches: [Int], peak: Int) {
        let catalog = try makeCatalog()
        let fileSystem = TestFileSystem()
        fileSystem.set(absolute("Library"), fileNames.map { file($0) })
        _ = try queueEverything(catalog)
        // Later entries finish first so completion order differs from entry order.
        let decoder = ConcurrencyProbeDecoder { index in
            .milliseconds((11 - index) * 5)
        }
        let indexer = makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            batchSize: 5,
            metadataConcurrency: concurrency
        )
        let report = try #require(try await indexer.runNextJob())
        #expect(report.processedFolderCount == 1)
        #expect(report.indexedMediaCount == 12)
        let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
        return (items, catalog.writer.batchSizes, decoder.maxActive)
    }

    let serial = try await run(concurrency: 1)
    let parallel = try await run(concurrency: 4)
    #expect(parallel.peak >= 2)
    #expect(parallel.peak <= 4)
    #expect(serial.items.map(\.displayName) == fileNames.sorted())
    #expect(parallel.items == serial.items)
    #expect(parallel.batches == serial.batches)
    #expect(serial.batches == [5, 5, 2])
}

@Test func concurrentCancellationBeforeMarkIndexedLeavesFolderNotIndexed() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    fileSystem.set(absolute("Library"), (0..<5).map { file("photo\($0).jpg") })
    _ = try queueEverything(catalog)
    let decoder = CancellationIgnoringDecoder()
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        metadataConcurrency: 8
    )

    let task = Task { try await indexer.runNextJob() }
    let deadline = ContinuousClock.now + .seconds(2)
    while decoder.startedCount < 5, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(decoder.startedCount == 5)
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }

    let folder = try #require(try catalog.database.folder(id: catalog.root.id))
    #expect(folder.indexState == .notIndexed)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
}

@Test func concurrentChunkFailureFlushesFullBatchesBeforeFailingEntry() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let names = (0..<25).map { String(format: "photo%02d.jpg", $0) } + ["zfail.jpg"]
    fileSystem.set(absolute("Library"), names.map { file($0) })
    _ = try queueEverything(catalog)
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: FailingPathDecoder(),
        batchSize: 25,
        metadataConcurrency: 8
    )

    await #expect(throws: IndexingError.imageDecoderUnavailable) {
        _ = try await indexer.runNextJob()
    }
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).map(\.displayName) == Array(names.dropLast()))
    #expect(catalog.writer.batchSizes == [25])
    #expect(try catalog.database.folder(id: catalog.root.id)?.indexState == .stale)
    #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
}
