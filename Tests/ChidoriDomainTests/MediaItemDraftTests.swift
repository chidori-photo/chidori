import Testing
@testable import ChidoriDomain

private func makeDraft(
    volumeID: Int64 = 1,
    folderID: Int64 = 2,
    kind: MediaKind = .photo,
    metadata: TechnicalMetadata? = nil,
    fileSize: Int64 = 10
) throws -> MediaItemDraft {
    let resolved = try metadata ?? .photo(PhotoMetadata(width: 10, height: 20))
    return try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: kind,
        path: try RelativePath("Library/2024/photo.jpg"),
        randomKey: try #require(RandomKey(7)),
        metadata: resolved,
        fileSize: fileSize,
        modifiedAt: 1000,
        dateAdded: 2000
    )
}

@Test func mediaItemDraftAcceptsMatchingKindsAndMetadata() throws {
    let photo = try makeDraft()
    #expect(photo.kind == .photo)
    let video = try makeDraft(
        kind: .video,
        metadata: .video(try VideoMetadata(width: 100, height: 80, durationMilliseconds: 500, codec: "h264"))
    )
    #expect(video.kind == .video)
    let unsupported = try makeDraft(kind: .unsupported, metadata: .unsupported)
    #expect(unsupported.kind == .unsupported)
}

@Test func mediaItemDraftRejectsInvalidIdentitySizeOrKindMetadataPairing() {
    let photo = TechnicalMetadata.photo(try! PhotoMetadata(width: 10, height: 20))
    let video = TechnicalMetadata.video(try! VideoMetadata(width: 10, height: 20, durationMilliseconds: 10, codec: "h264"))

    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(volumeID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(folderID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(fileSize: -1)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(kind: .photo, metadata: video)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(kind: .video, metadata: photo)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try makeDraft(kind: .photo, metadata: .unsupported)
    }
}
