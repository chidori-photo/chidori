// Covers features/indexing/media-model.feature, and thumbnails of renamed files
// in features/indexing/name-conflicts.feature.
import Testing
@testable import ChidoriDomain

private let hash64 = String(repeating: "b", count: 64)

private func validPhotoItem(
    id: Int64 = 1,
    volumeID: Int64 = 2,
    folderID: Int64 = 3,
    kind: MediaKind = .photo,
    path: String = "Library/2024/IMG_0001.JPG",
    metadata: TechnicalMetadata? = nil,
    fileSize: Int64 = 1234,
    fingerprint: ContentFingerprint? = nil
) throws -> MediaItem {
    let resolvedMetadata = try metadata ?? .photo(PhotoMetadata(width: 100, height: 50))
    return try MediaItem(
        id: id,
        volumeID: volumeID,
        folderID: folderID,
        kind: kind,
        path: try RelativePath(path),
        randomKey: try #require(RandomKey(42)),
        metadata: resolvedMetadata,
        fileSize: fileSize,
        modifiedAt: 1_700_000_000_000,
        dateAdded: 1_700_000_001_000,
        contentFingerprint: fingerprint
    )
}

@Test func mediaItemExposesDisplayNameAndMatchingFingerprint() throws {
    let fingerprint = try ContentFingerprint(fileSize: 1234, sha256: hash64)
    let item = try validPhotoItem(fingerprint: fingerprint)
    #expect(item.displayName == "IMG_0001.JPG")
    #expect(item.contentFingerprint == fingerprint)
}

@Test func mediaItemRejectsInvalidIdentitySizeKindOrMetadataPairing() {
    let photo = TechnicalMetadata.photo(try! PhotoMetadata(width: 100, height: 50))
    let video = TechnicalMetadata.video(try! VideoMetadata(width: 100, height: 50, durationMilliseconds: 10, codec: "h264"))

    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(id: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(volumeID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(folderID: 0)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(fileSize: -1)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .photo, metadata: video)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .video, metadata: photo)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .unsupported, metadata: photo)
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(kind: .photo, metadata: .unsupported)
    }
    let mismatched = try? ContentFingerprint(fileSize: 9999, sha256: hash64)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try validPhotoItem(fingerprint: mismatched)
    }
}

@Test func mediaItemAcceptsValidVideoAndUnsupportedKinds() throws {
    let videoMetadata = try VideoMetadata(
        width: 1920,
        height: 1080,
        durationMilliseconds: 1000,
        codec: "h264"
    )
    let video = try validPhotoItem(kind: .video, metadata: .video(videoMetadata))
    #expect(video.kind == .video)

    let unsupported = try validPhotoItem(kind: .unsupported, metadata: .unsupported)
    #expect(unsupported.kind == .unsupported)
}

@Test func fileInANewSpellingKeepsItsThumbnail() throws {
    let item = try validPhotoItem()
    #expect(try validPhotoItem(path: "Library/2024/img_0001.jpg").isSameFile(as: item))
    #expect(try !validPhotoItem(path: "Library/2024/IMG_0002.JPG").isSameFile(as: item))
}
