import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

@Test func invalidThumbnailRequestIsRejected() throws {
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 0,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            mountPath: "/Volumes",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "",
            mountPath: "/Volumes",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            mountPath: "/Volumes",
            volumeID: 0,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: 10,
            modifiedAt: 1,
            editVersion: 0
        )
    }
    #expect(throws: ThumbnailServiceError.invalidRequest) {
        _ = try ThumbnailRequest(
            itemID: 1,
            kind: .photo,
            absolutePath: "/Volumes/library/a.jpg",
            mountPath: "/Volumes",
            volumeID: 1,
            relativePath: try RelativePath("Library/a.jpg"),
            fileSize: -1,
            modifiedAt: 1,
            editVersion: 0
        )
    }
}

@Test func unsupportedKindAndInvalidGeneratorDataFailWithoutCaching() async throws {
    let clock = FakeClock(10)
    let generator = TestGenerator { path, _ in
        if path.hasSuffix("bad.jpg") {
            return Data([0x01, 0x02, 0x03, 0x04])
        }
        return jpeg(tag: 1)
    }
    let store = TestFileStore()
    let index = TestCacheIndex()
    let service = ThumbnailService(
        generator: generator,
        fileStore: store,
        cacheIndex: index,
        clock: clock,
        budget: try budget(high: 1_000_000, low: 500_000)
    )
    let unsupported = try request(itemID: 1, path: "raw.cr2", kind: .unsupported)
    do {
        _ = try await service.requestThumbnail(for: unsupported)
        Issue.record("expected unsupported")
    } catch let error as ImageDecodingError {
        #expect(error == .unsupported)
    }
    #expect(generator.calls().isEmpty)
    #expect(index.upserts().isEmpty)

    let bad = try request(itemID: 2, path: "bad.jpg")
    do {
        _ = try await service.requestThumbnail(for: bad)
        Issue.record("expected invalidThumbnailData")
    } catch let error as ThumbnailServiceError {
        #expect(error == .invalidThumbnailData)
    }
    #expect(generator.calls().count == 1)
    #expect(index.upserts().isEmpty)
    #expect(!store.contains(try key(for: bad)))
}
