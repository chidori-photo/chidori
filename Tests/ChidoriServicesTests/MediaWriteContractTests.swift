import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addRoot(to catalog: any CatalogWriter) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
}

private func assertFolderUpsertContract(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let rootVolume = try #require(try catalog.volume(id: root.volumeID))
    #expect(rootVolume.identity.kind == .network)
    #expect(try catalog.volume(id: 999_999) == nil)

    let rootFolder = try #require(try catalog.folder(id: root.id))
    #expect(rootFolder.id == root.id)
    #expect(rootFolder.volumeID == root.volumeID)
    #expect(rootFolder.parentID == nil)
    #expect(rootFolder.path == root.path)
    #expect(rootFolder.indexState == .notIndexed)
    #expect(try catalog.folder(id: 999_999) == nil)

    let childPath = try RelativePath("Library/2024")
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: childPath,
        indexState: .notIndexed
    )
    #expect(child.id > root.id)
    #expect(child.volumeID == root.volumeID)
    #expect(child.parentID == root.id)
    #expect(child.path == childPath)
    #expect(child.displayName == "2024")
    #expect(child.indexState == .notIndexed)
    #expect(try catalog.folder(id: child.id) == child)

    let again = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: childPath,
        indexState: .indexed
    )
    #expect(again == child)
    #expect(again.indexState == .notIndexed)

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: 999_999,
            path: try RelativePath("Library/Missing"),
            indexState: .notIndexed
        )
    }
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID + 100,
            parentID: root.id,
            path: try RelativePath("Library/WrongVolume"),
            indexState: .notIndexed
        )
    }
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath("Elsewhere/Child"),
            indexState: .notIndexed
        )
    }
}

@Test func fakeCatalogSatisfiesFolderUpsertContract() throws {
    try assertFolderUpsertContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesFolderUpsertContract() throws {
    try assertFolderUpsertContract(try CatalogDatabase(path: ":memory:"))
}

private func makePhotoDraft(
    volumeID: Int64,
    folderID: Int64,
    path: String = "Library/2024/photo.jpg",
    width: Int = 100,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    dateAdded: Int64 = 5_000,
    randomKey: Int64 = 10
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath(path),
        randomKey: try #require(RandomKey(randomKey)),
        metadata: .photo(try PhotoMetadata(
            captureDate: 1234,
            width: width,
            height: 50,
            orientation: .right
        )),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: dateAdded
    )
}

private func assertMediaUpsertContract(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/2024"),
        indexState: .notIndexed
    )

    let photo = try makePhotoDraft(volumeID: root.volumeID, folderID: child.id)
    let video = try MediaItemDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        kind: .video,
        path: try RelativePath("Library/2024/clip.mkv"),
        randomKey: try #require(RandomKey(20)),
        metadata: .video(try VideoMetadata(
            captureDate: 4321,
            width: 640,
            height: 480,
            durationMilliseconds: 2_000,
            codec: "h264"
        )),
        fileSize: 200,
        modifiedAt: 2_000,
        dateAdded: 5_001
    )
    let unsupported = try MediaItemDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        kind: .unsupported,
        path: try RelativePath("Library/2024/file.raw"),
        randomKey: try #require(RandomKey(30)),
        metadata: .unsupported,
        fileSize: 300,
        modifiedAt: 3_000,
        dateAdded: 5_002
    )

    try catalog.upsertMediaItems([photo, video, unsupported])
    let items = try catalog.mediaItems(inFolder: child.id)
    #expect(items.count == 3)
    #expect(items.map(\.id) == items.map(\.id).sorted())
    #expect(items.map(\.kind) == [.photo, .video, .unsupported])
    #expect(items.map(\.path.displayPath) == [
        "Library/2024/photo.jpg",
        "Library/2024/clip.mkv",
        "Library/2024/file.raw",
    ])
    #expect(items.map(\.randomKey.rawValue) == [10, 20, 30])
    #expect(items.map(\.fileSize) == [100, 200, 300])
    #expect(items.map(\.modifiedAt) == [1_000, 2_000, 3_000])
    #expect(items.map(\.dateAdded) == [5_000, 5_001, 5_002])
    #expect(items[0].metadata == .photo(try PhotoMetadata(
        captureDate: 1234,
        width: 100,
        height: 50,
        orientation: .right
    )))
    #expect(items[1].metadata == .video(try VideoMetadata(
        captureDate: 4321,
        width: 640,
        height: 480,
        durationMilliseconds: 2_000,
        codec: "h264"
    )))
    #expect(items[2].metadata == .unsupported)
    #expect(items.allSatisfy { $0.contentFingerprint == nil })
    #expect(try catalog.mediaItems(inFolder: 999_999).isEmpty)

    // Updating the same canonical path keeps ID, random key and date added.
    let originalPhoto = items[0]
    let updatedPhoto = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        width: 200,
        fileSize: 150,
        modifiedAt: 1_500,
        dateAdded: 9_999,
        randomKey: 99
    )
    try catalog.upsertMediaItems([updatedPhoto])
    let afterUpdate = try catalog.mediaItems(inFolder: child.id)
    #expect(afterUpdate.count == 3)
    let updated = try #require(afterUpdate.first(where: { $0.path.canonicalKey == "library/2024/photo.jpg" }))
    #expect(updated.id == originalPhoto.id)
    #expect(updated.randomKey.rawValue == 10)
    #expect(updated.dateAdded == 5_000)
    #expect(updated.fileSize == 150)
    #expect(updated.modifiedAt == 1_500)
    #expect(updated.metadata == .photo(try PhotoMetadata(
        captureDate: 1234,
        width: 200,
        height: 50,
        orientation: .right
    )))

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        try catalog.upsertMediaItems([
            try makePhotoDraft(volumeID: root.volumeID, folderID: 999_999, path: "Library/missing.jpg"),
        ])
    }
    #expect(throws: CatalogError.invalidFolder) {
        try catalog.upsertMediaItems([
            try makePhotoDraft(
                volumeID: root.volumeID + 100,
                folderID: child.id,
                path: "Library/2024/wrong-volume.jpg"
            ),
        ])
    }
}

@Test func fakeCatalogSatisfiesMediaUpsertContract() throws {
    try assertMediaUpsertContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMediaUpsertContract() throws {
    try assertMediaUpsertContract(try CatalogDatabase(path: ":memory:"))
}
