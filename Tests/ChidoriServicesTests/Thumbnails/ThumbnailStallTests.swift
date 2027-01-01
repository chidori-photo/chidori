// Covers a NAS that doesn't answer in features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Blocks its thread as ImageIO does while the NAS is stalled.
private struct StalledGenerator: ThumbnailGenerator {
    let stall: StalledReads

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> ReadPicture {
        try stall.block()
        return ReadPicture(data: jpeg(tag: 1), file: nil)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ThumbnailStallTests {
    private let stall = StalledReads()
    private let store = TestFileStore()

    private func makeService(
        reader: NASReader = ThumbnailService.makeReader()
    ) throws -> ThumbnailService {
        ThumbnailService(
            generator: StalledGenerator(stall: stall),
            fileStore: store,
            cacheIndex: TestCacheIndex(),
            clock: FakeClock(10),
            budget: try budget(high: 1_000_000, low: 500_000),
            reader: reader
        )
    }

    private func start(
        _ numbers: ClosedRange<Int64>, on service: ThumbnailService
    ) throws -> [Task<ThumbnailResult, any Error>] {
        try numbers.map { number in
            let item = try request(itemID: number, path: "\(number).jpg")
            return Task { try await service.requestThumbnail(for: item) }
        }
    }

    @Test func thumbnailsNobodyNeedsAnymoreDontHoldUpNewOnes() async throws {
        defer { stall.open() }
        let service = try makeService()
        let old = try start(1...16, on: service)
        try await stall.waitForBlocked(16)
        for task in old {
            task.cancel()
        }
        stall.letNewReadsPass()

        let new = try request(itemID: 17, path: "new.jpg")
        #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 1))
        #expect(stall.blockedCount == 16)

        stall.open()
        for task in old {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test func scrollingDuringAStallLeavesALimitedNumberOfReadsBehind() async throws {
        defer { stall.open() }
        let reader = ThumbnailService.makeReader()
        let service = try makeService(reader: reader)
        for screen: Int64 in 0..<4 {
            let requests = try start(screen * 16 + 1...screen * 16 + 16, on: service)
            // There are threads for one and a half screens. The rest has to wait.
            try await stall.waitForBlocked(screen == 0 ? 16 : 24)
            try await waitUntil { reader.waitingCount == [0, 8, 16, 16][Int(screen)] }
            for request in requests {
                request.cancel()
                await #expect(throws: CancellationError.self) { try await request.value }
            }
        }
        #expect(stall.startedCount == 24)

        stall.open()
        let new = try request(itemID: 100, path: "new.jpg")
        #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 1))
    }

    @Test func thumbnailThatTakesTooLongFailsAndMakesRoom() async throws {
        defer { stall.open() }
        let timeLimit = ManualTimeLimit()
        let service = try makeService(
            reader: NASReader(maxReads: 8, maxThreads: 16) { timeLimit.schedule($0) }
        )
        let slow = try start(1...8, on: service)
        try await stall.waitForBlocked(8)
        timeLimit.pass()
        for task in slow {
            await #expect(throws: NASReadError.timedOut) { try await task.value }
        }

        stall.letNewReadsPass()
        let new = try request(itemID: 9, path: "new.jpg")
        #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 1))
        // What arrives after the time limit is dropped.
        stall.open()
        try await waitUntil { stall.allEnded }
        #expect(store.keys() == [try key(for: new)])
    }

    private func makePhoto(in database: CatalogDatabase) throws -> MediaItem {
        let root = try database.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        ))
        return try MediaItem(
            id: 1, volumeID: root.volumeID, folderID: root.id, kind: .photo,
            path: try RelativePath("Library/a.jpg"),
            metadata: .photo(try PhotoMetadata(
                captureDate: 100, width: 10, height: 20, orientation: .up
            )),
            fileSize: 100, modifiedAt: 1_000, dateAdded: 1, contentFingerprint: nil
        )
    }

    /// A NAS can take long to answer without being gone, for example after a restart.
    @Test func slowFirstLookupOfTheVolumeDelaysThumbnailsInsteadOfFailingThem() async throws {
        defer { stall.open() }
        let database = try CatalogDatabase(path: ":memory:")
        let item = try makePhoto(in: database)
        let timeLimit = ManualTimeLimit()
        let builder = ThumbnailRequestBuilder(
            store: database,
            mountResolver: FakeMountResolver(stall: stall),
            // The time that the status display waits is over at once.
            lookup: ThumbnailRequestBuilder.makeLookup { limit, stopWaiting in
                if limit == MountPathLookup.longWait {
                    stopWaiting()
                } else {
                    timeLimit.schedule(stopWaiting)
                }
            }
        )
        let request = Task { try await builder.makeRequest(for: item) }
        try await stall.waitForBlocked(1)
        try await waitUntil { timeLimit.waitingCount == 1 }
        stall.open()
        #expect(try await request.value.absolutePath == "/Volumes/Share/Library/a.jpg")
    }

    @Test func requestsDontWaitForASlowLookupOfTheVolume() async throws {
        defer { stall.open() }
        let database = try CatalogDatabase(path: ":memory:")
        let item = try makePhoto(in: database)
        let resolver = FakeMountResolver(stall: nil)
        let builder = ThumbnailRequestBuilder(store: database, mountResolver: resolver)
        let before = try await builder.makeRequest(for: item)
        resolver.setStall(stall)

        let requests = (1...3).map { _ in Task { try await builder.makeRequest(for: item) } }
        for request in requests {
            #expect(try await request.value == before)
        }
        // They shared one lookup, which still blocks a thread of its own.
        #expect(stall.startedCount == 1)
        #expect(stall.blockedCount == 1)
    }
}
