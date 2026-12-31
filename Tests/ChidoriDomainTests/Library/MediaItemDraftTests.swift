// Covers features/indexing/media-model.feature, name-conflicts.feature and
// missing-files-and-folders.feature.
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

@Test func mediaItemDraftAcceptsOptionalFingerprintMatchingFileSize() throws {
    let fingerprint = try ContentFingerprint(fileSize: 10, sha256: String(repeating: "a", count: 64))
    let withFingerprint = try MediaItemDraft(
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: try RelativePath("Library/2024/photo.jpg"),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: fingerprint
    )
    #expect(withFingerprint.contentFingerprint == fingerprint)
    let without = try MediaItemDraft(
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: try RelativePath("Library/2024/photo.jpg"),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
    #expect(without.contentFingerprint == nil)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try MediaItemDraft(
            volumeID: 1,
            folderID: 2,
            kind: .photo,
            path: try RelativePath("Library/2024/photo.jpg"),
            metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
            fileSize: 9,
            modifiedAt: 1_000,
            dateAdded: 2_000,
            contentFingerprint: fingerprint
        )
    }
}

@Test func mediaItemDraftAndItemExposeProvisionalFlag() throws {
    let path = try RelativePath("Library/2024/new.jpg")
    let draft = try MediaItemDraft(
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        isProvisional: true
    )
    #expect(draft.isProvisional)
    let item = try MediaItem(
        id: 3,
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil,
        isProvisional: true
    )
    #expect(item.isProvisional)
    #expect(!item.isMissing)
}

@Test func draftSecondNameIsAnotherSpellingOfTheSameNameAndEmptyFileIsNotProvisional() throws {
    let path = try RelativePath("Library/2024/photo.jpg")
    let valid = try MediaItemDraft(
        volumeID: 1, folderID: 2, kind: .photo, path: path,
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 0, modifiedAt: 1_000, dateAdded: 2_000,
        isProvisional: true, otherName: "Photo.jpg"
    )
    #expect(!valid.isProvisional && valid.otherName == "Photo.jpg")
    for otherName in ["", "other.jpg", "photo.jpg", "2024/photo.jpg"] {
        #expect(throws: CatalogError.invalidMediaItem) {
            _ = try MediaItemDraft(
                volumeID: 1, folderID: 2, kind: .photo, path: path,
                metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
                fileSize: 10, modifiedAt: 1_000, dateAdded: 2_000, otherName: otherName
            )
        }
    }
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

@Test func anUnchangedDraftKeepsTheMarkOfANewItem() throws {
    let path = try RelativePath("Library/2024/photo.jpg")
    let item = try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil,
        isProvisional: true
    )
    #expect(try MediaItemDraft(unchanged: item, path: path, otherName: nil).isProvisional)
    let compared = try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil
    )
    #expect(try !MediaItemDraft(unchanged: compared, path: path, otherName: nil).isProvisional)
}
