// Covers adoption in features/indexing/media-missing-state.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeAdoptionDraft(
    volumeID: Int64,
    folderID: Int64,
    path: String,
    dateAdded: Int64,
    fingerprint: ContentFingerprint?,
    isProvisional: Bool
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath(path),
        metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: dateAdded,
        contentFingerprint: fingerprint,
        isProvisional: isProvisional
    )
}

@Test func grdbCatalogSatisfiesRenameMoveAdoptionContract() throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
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
            dateAdded: 5_000,
            fingerprint: fingerprint,
            isProvisional: false
        ),
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: newPath,
            dateAdded: 6_000,
            fingerprint: fingerprint,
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
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded + 1,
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
    #expect(adopted.dateAdded == missing.dateAdded)
    #expect(adopted.path.displayPath == newPath)
    #expect(!adopted.isMissing)
    #expect(!adopted.isProvisional)
    #expect(adopted.contentFingerprint == fingerprint)
}

/// A check found the match, and until it was saved, another photo took the place of the missing item.
/// The two are no longer the same photo, so the label stays where it is.
@Test func grdbCatalogDoesNotAdoptAnItemThatStandsForAnotherPhotoByNow() throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let fingerprint = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeAdoptionDraft(
            volumeID: root.volumeID, folderID: root.id, path: "Library/old.jpg", dateAdded: 5_000,
            fingerprint: fingerprint, isProvisional: false
        ),
        try makeAdoptionDraft(
            volumeID: root.volumeID, folderID: root.id, path: "Library/new.jpg", dateAdded: 6_000,
            fingerprint: fingerprint, isProvisional: true
        ),
    ])
    let seeded = try catalog.mediaItems(inFolder: root.id)
    let old = try #require(seeded.first { $0.displayName == "old.jpg" })
    let new = try #require(seeded.first { $0.displayName == "new.jpg" })
    _ = try catalog.setMediaItemColorLabels([old], label: .red)
    try catalog.markMediaItemsMissing(ids: [old.id])
    let match = RenameMoveAdoption(item: try old.copy(path: new.path), removeProvisionalID: new.id)
    try catalog.setContentFingerprint(
        folderID: root.id, canonicalKey: old.path.canonicalKey,
        fingerprint: ContentFingerprint(fileSize: 100, sha256: String(repeating: "c", count: 64))
    )
    let before = try catalog.mediaItems(ids: [old.id, new.id])

    #expect(try catalog.applyRenameMoveAdoptions(markingMissingIDs: [], adoptions: [match]).isEmpty)
    #expect(try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [],
        adoptions: [
            RenameMoveAdoption(item: old.copy(path: RelativePath("Library/other.jpg"))),
        ]
    ).isEmpty)
    #expect(try catalog.mediaItems(ids: [old.id, new.id]) == before)
    #expect(before.map(\.colorLabel) == [.red, nil])
}

@Test func grdbCatalogAdoptsOverAProvisionalItemInAnotherSpelling() throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let fingerprint = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "b", count: 64))
    try catalog.upsertMediaItems([
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: "Library/old.jpg",
            dateAdded: 5_000,
            fingerprint: fingerprint,
            isProvisional: false
        ),
        try makeAdoptionDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: "Library/Case.jpg",
            dateAdded: 6_000,
            fingerprint: fingerprint,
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
        metadata: missing.metadata,
        fileSize: missing.fileSize,
        modifiedAt: missing.modifiedAt,
        dateAdded: missing.dateAdded,
        contentFingerprint: fingerprint
    )
    _ = try catalog.applyRenameMoveAdoptions(
        markingMissingIDs: [],
        adoptions: [
            RenameMoveAdoption(item: differentSpelling, removeProvisionalID: provisional.id),
        ]
    )
    let items = try catalog.mediaItems(inFolder: root.id)
    #expect(items.map(\.id) == [missing.id])
    #expect(items.first?.path.displayPath == "Library/case.jpg")
    #expect(items.first?.isMissing == false)
}
