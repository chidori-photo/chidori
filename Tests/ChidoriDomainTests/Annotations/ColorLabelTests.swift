import Testing
import ChidoriDomain

@Test func folderColorLabelStartsUnsetAndCanBeSetAndCleared() throws {
    let path = try RelativePath("Library/Photos")
    var folder = Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: path,
        indexState: .indexed
    )
    #expect(folder.colorLabel == nil)

    folder.setColorLabel(.red)
    #expect(folder.colorLabel == .red)
    folder.setColorLabel(.purple)
    #expect(folder.colorLabel == .purple)
    folder.setColorLabel(nil)
    #expect(folder.colorLabel == nil)
    #expect(folder.indexState == .indexed)
    #expect(folder.path == path)
}

@Test func mediaItemColorLabelStartsUnsetAndWithColorLabelPreservesIdentity() throws {
    let metadata = try PhotoMetadata(width: 10, height: 20)
    let item = try MediaItem(
        id: 7,
        volumeID: 1,
        folderID: 1,
        kind: .photo,
        path: try RelativePath("Library/photo.jpg"),
        randomKey: try #require(RandomKey(42)),
        metadata: .photo(metadata),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil
    )
    #expect(item.colorLabel == nil)

    let labeled = item.withColorLabel(.blue)
    #expect(labeled.colorLabel == .blue)
    #expect(labeled.id == item.id)
    #expect(labeled.randomKey == item.randomKey)
    #expect(labeled.path == item.path)
    #expect(item.colorLabel == nil)

    let cleared = labeled.withColorLabel(nil)
    #expect(cleared.colorLabel == nil)
    #expect(cleared.id == item.id)
}
