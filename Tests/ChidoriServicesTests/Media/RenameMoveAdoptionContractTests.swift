import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeAdoptionDraft(
    volumeID: Int64,
    folderID: Int64,
    path: String,
    randomKey: Int64,
    dateAdded: Int64,
    fingerprint: ContentFingerprint?,
    isProvisional: Bool
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath(path),
        randomKey: try #require(RandomKey(randomKey)),
        metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: dateAdded,
        contentFingerprint: fingerprint,
        isProvisional: isProvisional
    )
}

private func assertRenameMoveAdoptionContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let oldPath = "Library/old.jpg"
    let newPath = "Library/renamed.jpg"
    let fingerprint = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "9", count: 64))

    try catalog.upsertMediaItems([
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: oldPath,
            randomKey: 11,
            dateAdded: 5_000,
            fingerprint: fingerprint,
            isProvisional: false
        ),
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: newPath,
            randomKey: 22,
            dateAdded: 6_000,
            fingerprint: nil,
            isProvisional: true
        ),
    ])
    let seeded = try catalog.mediaItems(inFolder: root.id)
    #expect(seeded.count == 2)
    let missing = try #require(seeded.first(where: { $0.path.displayPath == oldPath }))
    let provisional = try #require(seeded.first(where: { $0.path.displayPath == newPath }))
    #expect(provisional.isProvisional)
    #expect(!missing.isProvisional)

    let wrongIdentity = try MediaItem(
        id: missing.id,
        volumeID: missing.volumeID,
        folderID: missing.folderID,
        kind: .photo,
        path: try RelativePath(newPath),
        randomKey: try #require(RandomKey(99)),
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded,
        contentFingerprint: fingerprint
    )
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try catalog.applyRenameMoveAdoptions(
            markingMissingIDs: [missing.id],
            adoptions: [
                RenameMoveAdoption(item: wrongIdentity, removeProvisionalID: provisional.id),
            ]
        )
    }
    let afterFailed = try catalog.mediaItems(inFolder: root.id)
    #expect(afterFailed.count == 2)
    #expect(afterFailed.first(where: { $0.id == missing.id })?.isMissing == false)
    #expect(afterFailed.first(where: { $0.id == provisional.id })?.isProvisional == true)

    // The provisional removal must itself be a provisional row.
    let goodCandidate = try MediaItem(
        id: missing.id,
        volumeID: missing.volumeID,
        folderID: missing.folderID,
        kind: .photo,
        path: try RelativePath(newPath),
        randomKey: missing.randomKey,
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded,
        contentFingerprint: fingerprint
    )
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try catalog.applyRenameMoveAdoptions(
            markingMissingIDs: [missing.id],
            adoptions: [
                RenameMoveAdoption(item: goodCandidate, removeProvisionalID: missing.id),
            ]
        )
    }
    #expect(try catalog.mediaItems(inFolder: root.id).count == 2)
    #expect(try catalog.mediaItems(inFolder: root.id).first(where: { $0.id == missing.id })?.isMissing == false)

    let results = try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [missing.id],
        adoptions: [
            RenameMoveAdoption(item: goodCandidate, removeProvisionalID: provisional.id),
        ]
    )
    #expect(results == [goodCandidate])
    let items = try catalog.mediaItems(inFolder: root.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted == goodCandidate)
    #expect(adopted.id == missing.id)
    #expect(adopted.randomKey == missing.randomKey)
    #expect(adopted.dateAdded == missing.dateAdded)
    #expect(adopted.path.displayPath == newPath)
    #expect(!adopted.isMissing)
    #expect(!adopted.isProvisional)
    #expect(adopted.contentFingerprint == fingerprint)
}

@Test func fakeCatalogSatisfiesRenameMoveAdoptionContract() throws {
    try assertRenameMoveAdoptionContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesRenameMoveAdoptionContract() throws {
    try assertRenameMoveAdoptionContract(try CatalogDatabase(path: ":memory:"))
}

private func assertProvisionalSpellingContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    try catalog.upsertMediaItems([
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: "Library/old.jpg",
            randomKey: 11,
            dateAdded: 5_000,
            fingerprint: nil,
            isProvisional: false
        ),
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: "Library/Case.jpg",
            randomKey: 22,
            dateAdded: 6_000,
            fingerprint: nil,
            isProvisional: true
        ),
    ])
    let seeded = try catalog.mediaItems(inFolder: root.id)
    let missing = try #require(seeded.first(where: { $0.path.displayPath == "Library/old.jpg" }))
    let provisional = try #require(seeded.first(where: { $0.path.displayPath == "Library/Case.jpg" }))
    try catalog.markMediaItemsMissing(ids: [missing.id])

    let differentSpelling = try MediaItem(
        id: missing.id,
        volumeID: missing.volumeID,
        folderID: missing.folderID,
        kind: .photo,
        path: try RelativePath("Library/case.jpg"),
        randomKey: missing.randomKey,
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded,
        contentFingerprint: nil
    )
    #expect(throws: CatalogError.pathCollision(
        volumeID: root.volumeID,
        canonicalKey: "library/case.jpg"
    )) {
        _ = try catalog.applyRenameMoveAdoptions(
            markingMissingIDs: [],
            adoptions: [
                RenameMoveAdoption(
                    item: differentSpelling,
                    removeProvisionalID: provisional.id
                ),
            ]
        )
    }
    let unchanged = try catalog.mediaItems(inFolder: root.id)
    #expect(unchanged.count == 2)
    #expect(unchanged.first(where: { $0.id == provisional.id })?.isProvisional == true)
    #expect(unchanged.first(where: { $0.id == missing.id })?.isMissing == true)
}

@Test func fakeCatalogRejectsProvisionalSpellingCollision() throws {
    try assertProvisionalSpellingContract(FakeCatalog())
}

@Test func grdbCatalogRejectsProvisionalSpellingCollision() throws {
    try assertProvisionalSpellingContract(try CatalogDatabase(path: ":memory:"))
}
