// Covers features/indexing/catalog-indexer.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// Counts how many photos are read at the same time. The details depend on the number in the
/// name, so a test notices swapped results. With `waitsForPair`, the two reads of each pair wait
/// for each other, so two are in progress at once even on a busy Mac, without a sleep, and the
/// later entry returns first.
private final class CountedReads: @unchecked Sendable {
    private let condition = NSCondition()
    private let waitsForPair: Bool
    /// The test that made this, for an issue on a read's thread, which belongs to no test.
    private let test: TestInCharge
    /// Where the test made this. Reads run on threads that belong to no test.
    private let sourceLocation: SourceLocation
    private var active = 0
    private var peak = 0
    private var arrived: Set<Int> = []
    private var completed: Set<Int> = []

    init(waitsForPair: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        test = TestInCharge()
        self.waitsForPair = waitsForPair
        self.sourceLocation = sourceLocation
    }

    var maxActive: Int { condition.withLock { peak } }
    var decoder: FakeDecoder { FakeDecoder(photo: { try self.photo(atPath: $0) }) }

    private func photo(atPath path: String) throws -> PhotoMetadata {
        let index = Int((path as NSString).deletingPathExtension.suffix(2)) ?? 0
        condition.lock()
        active += 1
        peak = max(peak, active)
        defer {
            active -= 1
            condition.broadcast()
            condition.unlock()
        }
        if waitsForPair {
            let pair = index / 2 * 2
            let end = hangDeadline()
            arrived.insert(index)
            condition.broadcast()
            var met = arrived.isSuperset(of: [pair, pair + 1])
            while !met {
                guard condition.wait(until: end) else {
                    test.record(
                        "\(test.name): read \(index) never met the other read of its pair",
                        sourceLocation: sourceLocation)
                    break
                }
                met = arrived.isSuperset(of: [pair, pair + 1])
            }
            if met, index == pair {
                // The later entry returns first, so completion order differs from entry order.
                while !completed.contains(pair + 1) {
                    guard condition.wait(until: end) else {
                        test.record(
                            "\(test.name): read \(index) never saw read \(pair + 1) finish",
                            sourceLocation: sourceLocation)
                        break
                    }
                }
            } else if index != pair {
                completed.insert(index)
                condition.broadcast()
            }
        }
        return try PhotoMetadata(captureDate: Int64(index), width: 100 + index, height: 50, orientation: .up)
    }
}

@Test func metadataDecodingUsesBoundedConcurrencyAndPreservesItemOrder() async throws {
    let fileNames = (0..<12).map { String(format: "photo%02d.jpg", $0) }

    func run(concurrency: Int) async throws -> (items: [MediaItem], batches: [Int], peak: Int) {
        let catalog = try makeCatalog()
        let fileSystem = TestFileSystem()
        fileSystem.set(absolute("Library"), fileNames.map { file($0) })
        _ = try queueEverything(catalog)
        let reads = CountedReads(waitsForPair: concurrency > 1)
        let indexer = makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: reads.decoder,
            batchSize: 5,
            maxReads: concurrency
        )
        let report = try #require(try await indexer.runNextJob())
        #expect(report.processedFolderCount == 1)
        #expect(report.indexedMediaCount == 12)
        let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
        return (items, catalog.writer.batchSizes, reads.maxActive)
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
    let photos = StalledReads()
    defer { photos.open() }
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: photos.decoder,
        maxReads: 8
    )

    let task = Task { try await indexer.runNextJob() }
    try await photos.waitForBlocked(5)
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
        decoder: FakeDecoder(before: {
            if $0.hasSuffix("zfail.jpg") { throw ImageDecodingError.toolUnavailable }
        }),
        batchSize: 25,
        maxReads: 8
    )

    await #expect(throws: IndexingError.imageDecoderUnavailable) {
        _ = try await indexer.runNextJob()
    }
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).map(\.displayName) == Array(names.dropLast()))
    #expect(catalog.writer.batchSizes == [25])
    #expect(try catalog.database.folder(id: catalog.root.id)?.indexState == .stale)
    #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
}
