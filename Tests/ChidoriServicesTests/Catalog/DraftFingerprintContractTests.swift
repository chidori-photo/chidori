import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeDraft(
    volumeID: Int64,
    folderID: Int64,
    path: String,
    fileSize: Int64,
    modifiedAt: Int64,
    fingerprint: ContentFingerprint?
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath(path),
        metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: 5_000,
        contentFingerprint: fingerprint
    )
}

private func assertDraftFingerprintContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let path = "Library/photo.jpg"
    let first = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    let second = try ContentFingerprint(fileSize: 100, sha256: String(repeating: "b", count: 64))
    let third = try ContentFingerprint(fileSize: 120, sha256: String(repeating: "c", count: 64))

    try catalog.upsertMediaItems([
        try makeDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: path,
            fileSize: 100,
            modifiedAt: 1_000,
            fingerprint: first
        ),
    ])
    let created = try #require(try catalog.mediaItems(inFolder: root.id).first)
    #expect(created.contentFingerprint == first)

    // An unchanged draft without a fingerprint preserves the cached one.
    try catalog.upsertMediaItems([
        try makeDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: path,
            fileSize: 100,
            modifiedAt: 1_000,
            fingerprint: nil
        ),
    ])
    let preserved = try #require(try catalog.mediaItems(inFolder: root.id).first)
    #expect(preserved.id == created.id)
    #expect(preserved.contentFingerprint == first)

    // Another fingerprint is another photo, although size and time are the same. It gets an
    // item of its own, because the thumbnail of the old one has the same key.
    try catalog.upsertMediaItems([
        try makeDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: path,
            fileSize: 100,
            modifiedAt: 1_000,
            fingerprint: second
        ),
    ])
    let other = try #require(try catalog.mediaItems(inFolder: root.id).first)
    #expect(other.contentFingerprint == second)
    #expect(other.id != created.id)
    #expect(try catalog.mediaItems(inFolder: root.id).count == 1)

    // A changed file clears the old fingerprint when no new one is supplied.
    try catalog.upsertMediaItems([
        try makeDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: path,
            fileSize: 120,
            modifiedAt: 1_000,
            fingerprint: nil
        ),
    ])
    let cleared = try #require(try catalog.mediaItems(inFolder: root.id).first)
    #expect(cleared.contentFingerprint == nil)
    #expect(cleared.id == other.id)

    // A changed file with a new fingerprint stores it.
    try catalog.upsertMediaItems([
        try makeDraft(
            volumeID: root.volumeID,
            folderID: root.id,
            path: path,
            fileSize: 120,
            modifiedAt: 2_000,
            fingerprint: third
        ),
    ])
    let replaced = try #require(try catalog.mediaItems(inFolder: root.id).first)
    #expect(replaced.contentFingerprint == third)
    #expect(replaced.id == other.id)
    #expect(replaced.dateAdded == other.dateAdded)
}

@Test func fakeCatalogSatisfiesDraftFingerprintContract() throws {
    try assertDraftFingerprintContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesDraftFingerprintContract() throws {
    try assertDraftFingerprintContract(try CatalogDatabase(path: ":memory:"))
}
