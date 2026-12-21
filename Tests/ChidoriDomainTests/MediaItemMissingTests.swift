import Testing
@testable import ChidoriDomain

@Test func mediaItemMissingFlagDefaultsToPresentAndCanBeExplicit() throws {
    let path = try RelativePath("Library/2024/photo.jpg")
    let present = try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        randomKey: try #require(RandomKey(5)),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil
    )
    #expect(!present.isMissing)
    let missing = try MediaItem(
        id: 1,
        volumeID: 1,
        folderID: 2,
        kind: .photo,
        path: path,
        randomKey: try #require(RandomKey(5)),
        metadata: .photo(try PhotoMetadata(width: 10, height: 20)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil,
        isMissing: true
    )
    #expect(missing.isMissing)
}
