import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addMissingRoot(to catalog: any CatalogWriter) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try catalog.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
}

private func makeMissingDraft(
    volumeID: Int64,
    folderID: Int64,
    path: String,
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
        metadata: .photo(try PhotoMetadata(width: width, height: 50)),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: dateAdded
    )
}

private func assertMissingStateContract(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addMissingRoot(to: catalog)
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/2024"),
        indexState: .notIndexed
    )
    try catalog.upsertMediaItems([
        try makeMissingDraft(volumeID: root.volumeID, folderID: child.id, path: "Library/2024/a.jpg"),
        try makeMissingDraft(
            volumeID: root.volumeID,
            folderID: child.id,
            path: "Library/2024/b.jpg",
            randomKey: 11
        ),
    ])
    let initial = try catalog.mediaItems(inFolder: child.id)
    #expect(initial.count == 2)
    #expect(initial.allSatisfy { !$0.isMissing })
    let itemA = initial[0]
    let itemB = initial[1]

    // Unknown IDs fail atomically and leave other items unchanged.
    #expect(throws: CatalogError.mediaItemNotFound(999_999)) {
        try catalog.markMediaItemsMissing(ids: [itemA.id, 999_999])
    }
    let afterFailedMark = try catalog.mediaItems(inFolder: child.id)
    #expect(afterFailedMark.allSatisfy { !$0.isMissing })

    try catalog.markMediaItemsMissing(ids: [itemA.id])
    let afterMark = try catalog.mediaItems(inFolder: child.id)
    let markedA = try #require(afterMark.first(where: { $0.id == itemA.id }))
    #expect(markedA.isMissing)
    #expect(afterMark.first(where: { $0.id == itemB.id })?.isMissing == false)

    // Adopting a non-missing item or an unknown item is rejected.
    let beforeAdopt = markedA
    #expect(throws: CatalogError.mediaItemNotMissing(itemB.id)) {
        _ = try catalog.adoptMissingMediaItem(itemB)
    }
    let unknownItem = try MediaItem(
        id: 999_999,
        volumeID: root.volumeID,
        folderID: child.id,
        kind: .photo,
        path: try RelativePath("Library/2024/unknown.jpg"),
        randomKey: try #require(RandomKey(99)),
        metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
        fileSize: 10,
        modifiedAt: 1_000,
        dateAdded: 2_000,
        contentFingerprint: nil
    )
    #expect(throws: CatalogError.mediaItemNotFound(999_999)) {
        _ = try catalog.adoptMissingMediaItem(unknownItem)
    }

    // Misplaced paths and identity changes are rejected without mutation.
    let misplaced = try MediaItem(
        id: beforeAdopt.id,
        volumeID: beforeAdopt.volumeID,
        folderID: beforeAdopt.folderID,
        kind: .photo,
        path: try RelativePath("Elsewhere/moved.jpg"),
        randomKey: beforeAdopt.randomKey,
        metadata: beforeAdopt.metadata,
        fileSize: beforeAdopt.fileSize,
        modifiedAt: beforeAdopt.modifiedAt,
        dateAdded: beforeAdopt.dateAdded,
        contentFingerprint: nil
    )
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try catalog.adoptMissingMediaItem(misplaced)
    }
    let changedIdentity = try MediaItem(
        id: beforeAdopt.id,
        volumeID: beforeAdopt.volumeID,
        folderID: beforeAdopt.folderID,
        kind: .photo,
        path: try RelativePath("Library/2024/moved.jpg"),
        randomKey: try #require(RandomKey(77)),
        metadata: beforeAdopt.metadata,
        fileSize: beforeAdopt.fileSize,
        modifiedAt: beforeAdopt.modifiedAt,
        dateAdded: beforeAdopt.dateAdded,
        contentFingerprint: nil
    )
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try catalog.adoptMissingMediaItem(changedIdentity)
    }
    let stillMissing = try #require(
        try catalog.mediaItems(inFolder: child.id).first(where: { $0.id == itemA.id })
    )
    #expect(stillMissing == beforeAdopt)

    // A new path already occupied by another item is a collision.
    let collisionItem = try MediaItem(
        id: beforeAdopt.id,
        volumeID: beforeAdopt.volumeID,
        folderID: beforeAdopt.folderID,
        kind: .photo,
        path: itemB.path,
        randomKey: beforeAdopt.randomKey,
        metadata: beforeAdopt.metadata,
        fileSize: beforeAdopt.fileSize,
        modifiedAt: beforeAdopt.modifiedAt,
        dateAdded: beforeAdopt.dateAdded,
        contentFingerprint: nil
    )
    #expect(throws: CatalogError.pathCollision(
        volumeID: root.volumeID,
        canonicalKey: itemB.path.canonicalKey
    )) {
        _ = try catalog.adoptMissingMediaItem(collisionItem)
    }

    // Adopting at a fresh path updates metadata/fingerprint and keeps identity.
    let hash = String(repeating: "b", count: 64)
    let fingerprint = try ContentFingerprint(fileSize: 250, sha256: hash)
    let adoptedCandidate = try MediaItem(
        id: beforeAdopt.id,
        volumeID: beforeAdopt.volumeID,
        folderID: beforeAdopt.folderID,
        kind: .video,
        path: try RelativePath("Library/2024/moved.mkv"),
        randomKey: beforeAdopt.randomKey,
        metadata: .video(try VideoMetadata(
            captureDate: 1_500,
            width: 640,
            height: 480,
            durationMilliseconds: 2_000,
            codec: "h264"
        )),
        fileSize: 250,
        modifiedAt: 1_750,
        dateAdded: beforeAdopt.dateAdded,
        contentFingerprint: fingerprint
    )
    let adopted = try catalog.adoptMissingMediaItem(adoptedCandidate)
    #expect(adopted == adoptedCandidate)
    let afterAdopt = try catalog.mediaItems(inFolder: child.id)
    #expect(afterAdopt.count == 2)
    let storedAdopted = try #require(afterAdopt.first(where: { $0.id == itemA.id }))
    #expect(storedAdopted == adoptedCandidate)
    #expect(storedAdopted.randomKey == itemA.randomKey)
    #expect(storedAdopted.dateAdded == itemA.dateAdded)
    #expect(!storedAdopted.isMissing)
    #expect(storedAdopted.contentFingerprint == fingerprint)

    // A missing item restored at the same canonical path keeps identity.
    try catalog.markMediaItemsMissing(ids: [itemB.id])
    try catalog.upsertMediaItems([
        try makeMissingDraft(
            volumeID: root.volumeID,
            folderID: child.id,
            path: "Library/2024/b.jpg",
            width: 222,
            fileSize: 150,
            modifiedAt: 1_500,
            dateAdded: 9_999,
            randomKey: 88
        ),
    ])
    let restored = try #require(
        try catalog.mediaItems(inFolder: child.id).first(where: { $0.id == itemB.id })
    )
    #expect(!restored.isMissing)
    #expect(restored.randomKey == itemB.randomKey)
    #expect(restored.dateAdded == itemB.dateAdded)
    #expect(restored.fileSize == 150)
    #expect(restored.metadata == .photo(try PhotoMetadata(width: 222, height: 50)))

    // Folder stale transition is legal from indexed and rejected from not-indexed.
    let staleTarget = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/StaleTarget"),
        indexState: .indexing
    )
    _ = try catalog.markFolderIndexed(folderID: staleTarget.id)
    let staled = try catalog.markFolderStale(folderID: staleTarget.id)
    #expect(staled.indexState == .stale)
    let notIndexed = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/NotYet"),
        indexState: .notIndexed
    )
    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .stale)) {
        _ = try catalog.markFolderStale(folderID: notIndexed.id)
    }
    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try catalog.markFolderStale(folderID: 999_999)
    }
}

@Test func fakeCatalogSatisfiesMissingStateContract() throws {
    try assertMissingStateContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesMissingStateContract() throws {
    try assertMissingStateContract(try CatalogDatabase(path: ":memory:"))
}
