// Covers new photos in features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// One folder that was last checked at 1,000, with one new photo.
private func assertUnhashedItemsContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let folder = try catalog.upsertFolder(
        volumeID: root.volumeID, parentID: root.id,
        path: try RelativePath("Library/Trip"), indexState: .indexing
    )
    func save(hash: String?, isProvisional: Bool) throws {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID,
            folderID: folder.id,
            kind: .photo,
            path: try RelativePath("Library/Trip/a.jpg"),
            metadata: .photo(try PhotoMetadata(width: 10, height: 10)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 1_000,
            contentFingerprint: try hash.map {
                try ContentFingerprint(fileSize: 100, sha256: String(repeating: $0, count: 64))
            },
            isProvisional: isProvisional
        )])
    }
    func isFound(after start: Int64, upTo end: Int64) throws -> Bool {
        let ids = try catalog.folderIDsWithUnhashedItems(checkedAfter: start, upTo: end)
        #expect(ids.isSubset(of: [folder.id]))
        return !ids.isEmpty
    }
    try save(hash: nil, isProvisional: true)
    #expect(try !isFound(after: 0, upTo: 9_000), "Its folder has no complete check yet.")

    _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
    #expect(try isFound(after: 999, upTo: 1_000))
    #expect(try !isFound(after: 1_000, upTo: 9_000))
    #expect(try !isFound(after: 0, upTo: 999))

    // An outage left it stale. It can be rescanned, unlike a folder that is gone.
    _ = try catalog.markFolderStale(folderID: folder.id)
    #expect(try isFound(after: 0, upTo: 9_000))
    _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)

    let id = try #require(try catalog.mediaItems(inFolder: folder.id).first?.id)
    try catalog.markMediaItemsMissing(ids: [id])
    #expect(try !isFound(after: 0, upTo: 9_000), "It is missing.")

    try save(hash: "a", isProvisional: true)
    #expect(try !isFound(after: 0, upTo: 9_000), "It has a fingerprint.")
}

@Test func fakeCatalogFindsUnhashedItems() throws {
    try assertUnhashedItemsContract(FakeCatalog())
}

@Test func databaseFindsUnhashedItems() throws {
    try assertUnhashedItemsContract(try CatalogDatabase(path: ":memory:"))
}
