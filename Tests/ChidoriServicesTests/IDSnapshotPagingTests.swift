import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func pagedRoot<C: CatalogStore & CatalogWriter>(_ catalog: C) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
}

private func pagedDraft(folder: Folder, name: String, key: Int64) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: .photo,
        path: try RelativePath(folder.path.displayPath + "/\(name)"),
        randomKey: try #require(RandomKey(key)),
        metadata: .photo(try PhotoMetadata(captureDate: 100, width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
}

private func seedPagedItems<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws -> Folder {
    let root = try pagedRoot(catalog)
    let folder = Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    )
    try catalog.upsertMediaItems([
        try pagedDraft(folder: folder, name: "z.jpg", key: 1),
        try pagedDraft(folder: folder, name: "a.jpg", key: 2),
        try pagedDraft(folder: folder, name: "c.jpg", key: 3),
        try pagedDraft(folder: folder, name: "b.jpg", key: 4),
        try pagedDraft(folder: folder, name: "e.jpg", key: 5),
    ])
    return folder
}

private func assertPagedContentsContract<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws {
    let folder = try seedPagedItems(catalog)
    let all = try catalog.mediaItems(inFolder: folder.id)
    let idsByName = Dictionary(uniqueKeysWithValues: all.map { ($0.displayName, $0.id) })
    let expectedNames = ["a.jpg", "b.jpg", "c.jpg", "e.jpg", "z.jpg"]
    let expectedIDs = try expectedNames.map { try #require(idsByName[$0]) }

    let page = try GetFolderContentsPage(store: catalog, pageSize: 2).execute(folderID: folder.id)
    #expect(page.folder.id == folder.id)
    #expect(page.snapshot.itemIDs == expectedIDs)
    #expect(page.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    let remainingIDs = [expectedIDs[4], expectedIDs[1]]
    let requested = try GetMediaItems(store: catalog).execute(ids: remainingIDs)
    #expect(requested.map(\.id) == remainingIDs)
    let withUnknown = try GetMediaItems(store: catalog).execute(ids: [expectedIDs[0], 999_999, expectedIDs[3]])
    #expect(withUnknown.map(\.displayName) == ["a.jpg", "e.jpg"])
    #expect(try GetMediaItems(store: catalog).execute(ids: []).isEmpty)
    #expect(throws: CatalogError.invalidMediaItem) {
        _ = try GetMediaItems(store: catalog).execute(ids: [0])
    }

    let byIDs = try catalog.mediaItems(ids: remainingIDs)
    #expect(byIDs.map(\.id).sorted() == remainingIDs.sorted())
    #expect(try catalog.mediaItems(ids: [999_999]).isEmpty)

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try GetFolderContentsPage(store: catalog, pageSize: 2).execute(folderID: 999_999)
    }
}

@Test func fakeCatalogSatisfiesPagedSnapshotContract() throws {
    try assertPagedContentsContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesPagedSnapshotContract() throws {
    try assertPagedContentsContract(try CatalogDatabase(path: ":memory:"))
}

@Test func legacyFolderContentsIncludeSnapshotForEveryItem() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let folder = try seedPagedItems(catalog)
    let contents = try GetFolderContents(store: catalog).execute(folderID: folder.id)
    #expect(contents.snapshot.itemIDs == contents.items.map(\.id))
    #expect(contents.items.map(\.displayName) == ["a.jpg", "b.jpg", "c.jpg", "e.jpg", "z.jpg"])
}
