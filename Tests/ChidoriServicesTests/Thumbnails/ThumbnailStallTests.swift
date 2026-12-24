// Covers a NAS that doesn't answer in features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Blocks its thread as ImageIO does while the NAS is stalled.
private struct StalledGenerator: ThumbnailGenerator {
    let stall: StalledReads

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec
    ) async throws -> Data {
        try stall.block()
        return jpeg(tag: 1)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ThumbnailStallTests {
    private let stall = StalledReads()

    private func makeService() throws -> ThumbnailService {
        ThumbnailService(
            generator: StalledGenerator(stall: stall),
            fileStore: TestFileStore(),
            cacheIndex: TestCacheIndex(),
            clock: TestClock(10),
            budget: try budget(high: 1_000_000, low: 500_000)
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
        let old = try start(1...8, on: service)
        try await stall.waitForBlocked(8)
        for task in old {
            task.cancel()
        }
        stall.letNewReadsPass()

        let new = try request(itemID: 9, path: "new.jpg")
        #expect(try await service.requestThumbnail(for: new).data == jpeg(tag: 1))
        #expect(stall.blockedCount == 8)

        stall.open()
        for task in old {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test func requestsDontWaitForASlowLookupOfTheVolume() async throws {
        defer { stall.open() }
        let database = try CatalogDatabase(path: ":memory:")
        let root = try database.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        ))
        let item = try MediaItem(
            id: 1, volumeID: root.volumeID, folderID: root.id, kind: .photo,
            path: try RelativePath("Library/a.jpg"),
            metadata: .photo(try PhotoMetadata(
                captureDate: 100, width: 10, height: 20, orientation: .up
            )),
            fileSize: 100, modifiedAt: 1_000, dateAdded: 1, contentFingerprint: nil
        )
        let resolver = StallingMountResolver(stall: nil)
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
