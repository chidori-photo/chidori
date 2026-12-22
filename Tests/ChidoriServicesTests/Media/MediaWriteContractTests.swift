// Covers features/indexing/catalog-media-writes.feature.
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
        indexState: .indexing
    )
    #expect(child.id > root.id)
    #expect(child.volumeID == root.volumeID)
    #expect(child.parentID == root.id)
    #expect(child.path == childPath)
    #expect(child.displayName == "2024")
    #expect(child.indexState == .indexing)
    #expect(try catalog.folder(id: child.id) == child)

    let indexed = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)
    #expect(indexed.indexState == .indexed)
    let again = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: childPath,
        indexState: .notIndexed
    )
    #expect(again == indexed)
    #expect(again.indexState == .indexed)

    let fresh = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Fresh"),
        indexState: .notIndexed
    )
    #expect(fresh.indexState == .notIndexed)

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
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath("Library/2024/deep"),
            indexState: .notIndexed
        )
    }
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: nil,
            path: try RelativePath("Library/AnotherRoot"),
            indexState: .notIndexed
        )
    }
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath("library/2025"),
            indexState: .notIndexed
        )
    }
    #expect(throws: CatalogError.invalidFolder) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: child.id,
            path: childPath,
            indexState: .notIndexed
        )
    }

    let nfcPath = try RelativePath("Library/Caf\u{00E9}")
    _ = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: nfcPath,
        indexState: .notIndexed
    )
    #expect(throws: CatalogError.pathCollision(
        volumeID: root.volumeID,
        canonicalKey: nfcPath.canonicalKey
    )) {
        _ = try catalog.upsertFolder(
            volumeID: root.volumeID,
            parentID: root.id,
            path: try RelativePath("Library/Cafe\u{0301}"),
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
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding & MediaTestSeeding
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

    // Cached quick fingerprints survive unchanged file identity and clear on
    // either size or modification-time changes (fake and GRDB alike).
    let hash = String(repeating: "a", count: 64)
    let fingerprint = try ContentFingerprint(fileSize: updated.fileSize, sha256: hash)
    try catalog.setContentFingerprint(
        folderID: child.id,
        canonicalKey: updated.path.canonicalKey,
        fingerprint: fingerprint
    )
    #expect(try catalog.mediaItems(inFolder: child.id)
        .first(where: { $0.id == updated.id })?.contentFingerprint == fingerprint)

    let sameIdentity = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        width: 250,
        fileSize: 150,
        modifiedAt: 1_500,
        dateAdded: 7_777,
        randomKey: 98
    )
    try catalog.upsertMediaItems([sameIdentity])
    let preserved = try #require(
        try catalog.mediaItems(inFolder: child.id).first(where: { $0.id == updated.id })
    )
    #expect(preserved.contentFingerprint == fingerprint)
    #expect(preserved.metadata == .photo(try PhotoMetadata(
        captureDate: 1234,
        width: 250,
        height: 50,
        orientation: .right
    )))
    #expect(preserved.randomKey.rawValue == 10)
    #expect(preserved.dateAdded == 5_000)

    let changedModified = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        width: 250,
        fileSize: 150,
        modifiedAt: 1_600,
        dateAdded: 7_778,
        randomKey: 97
    )
    try catalog.upsertMediaItems([changedModified])
    let clearedByModified = try #require(
        try catalog.mediaItems(inFolder: child.id).first(where: { $0.id == updated.id })
    )
    #expect(clearedByModified.contentFingerprint == nil)

    let refreshedFingerprint = try ContentFingerprint(fileSize: 150, sha256: hash)
    try catalog.setContentFingerprint(
        folderID: child.id,
        canonicalKey: updated.path.canonicalKey,
        fingerprint: refreshedFingerprint
    )
    let changedSize = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        width: 250,
        fileSize: 160,
        modifiedAt: 1_600,
        dateAdded: 7_779,
        randomKey: 96
    )
    try catalog.upsertMediaItems([changedSize])
    let clearedBySize = try #require(
        try catalog.mediaItems(inFolder: child.id).first(where: { $0.id == updated.id })
    )
    #expect(clearedBySize.contentFingerprint == nil)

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
    #expect(throws: CatalogError.invalidMediaItem) {
        try catalog.upsertMediaItems([
            try makePhotoDraft(
                volumeID: root.volumeID,
                folderID: root.id,
                path: "Library/2024/misplaced.jpg"
            ),
        ])
    }
    #expect(throws: CatalogError.invalidMediaItem) {
        try catalog.upsertMediaItems([
            try makePhotoDraft(
                volumeID: root.volumeID,
                folderID: child.id,
                path: "Elsewhere/photo.jpg"
            ),
        ])
    }
    #expect(throws: CatalogError.pathCollision(
        volumeID: root.volumeID,
        canonicalKey: "library/2024/photo.jpg"
    )) {
        try catalog.upsertMediaItems([
            try makePhotoDraft(
                volumeID: root.volumeID,
                folderID: child.id,
                path: "Library/2024/Photo.JPG",
                randomKey: 95
            ),
        ])
    }
    #expect(try catalog.mediaItems(inFolder: child.id)
        .first(where: { $0.id == updated.id })?.path.displayPath == "Library/2024/photo.jpg")

    // A file that fails after a valid draft in the same batch rolls back the
    // whole batch, leaves existing rows untouched and consumes no ID.
    let countBeforeFailure = try catalog.mediaItems(inFolder: child.id).count
    let validNew = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        path: "Library/2024/new.jpg",
        randomKey: 500
    )
    let failing = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: 999_999,
        path: "Library/2024/failing.jpg",
        randomKey: 501
    )
    #expect(throws: CatalogError.folderNotFound(999_999)) {
        try catalog.upsertMediaItems([validNew, failing])
    }
    let afterFailedBatch = try catalog.mediaItems(inFolder: child.id)
    #expect(afterFailedBatch.count == countBeforeFailure)
    #expect(!afterFailedBatch.contains(where: { $0.path.lastComponent == "new.jpg" }))
    #expect(afterFailedBatch.first(where: { $0.id == updated.id })?.fileSize == 160)

    // Case variants inside one new batch are a collision, not a silent merge.
    let firstCase = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        path: "Library/2024/same.jpg",
        randomKey: 600
    )
    let secondCase = try makePhotoDraft(
        volumeID: root.volumeID,
        folderID: child.id,
        path: "Library/2024/SAME.JPG",
        randomKey: 601
    )
    #expect(throws: CatalogError.pathCollision(
        volumeID: root.volumeID,
        canonicalKey: "library/2024/same.jpg"
    )) {
        try catalog.upsertMediaItems([firstCase, secondCase])
    }
    #expect(try catalog.mediaItems(inFolder: child.id).count == countBeforeFailure)

    // Empty batches are no-ops.
    try catalog.upsertMediaItems([])
    #expect(try catalog.mediaItems(inFolder: child.id).count == countBeforeFailure)
}

@Test func fakeCatalogSatisfiesMediaUpsertContract() throws {
    try assertMediaUpsertContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMediaUpsertContract() throws {
    try assertMediaUpsertContract(try CatalogDatabase(path: ":memory:"))
}
