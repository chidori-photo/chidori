import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addSnapshotCatalogRoot<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
}

private func snapshotDraft(
    folder: Folder,
    name: String,
    randomKey: Int64
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: .photo,
        path: try RelativePath(folder.path.displayPath + "/\(name)"),
        randomKey: try #require(RandomKey(randomKey)),
        metadata: .photo(try PhotoMetadata(captureDate: 100, width: 10, height: 10)),
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
}

private func assertIDSnapshotContract<C: CatalogStore & CatalogWriter>(
    _ catalog: C
) throws {
    let root = try addSnapshotCatalogRoot(catalog)
    let child = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Child"),
        indexState: .indexed
    )
    let rootFolder = Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    )
    try catalog.upsertMediaItems([
        try snapshotDraft(folder: rootFolder, name: "z.jpg", randomKey: 1),
        try snapshotDraft(folder: rootFolder, name: "A.jpg", randomKey: 2),
        try snapshotDraft(folder: rootFolder, name: "b.jpg", randomKey: 3),
        try snapshotDraft(folder: child, name: "child.jpg", randomKey: 4),
    ])
    let rootItems = try catalog.mediaItems(inFolder: root.id)
    let idsByName = Dictionary(uniqueKeysWithValues: rootItems.map { ($0.displayName, $0.id) })
    let expected = [
        try #require(idsByName["A.jpg"]),
        try #require(idsByName["b.jpg"]),
        try #require(idsByName["z.jpg"]),
    ]

    #expect(try catalog.mediaItemIDs(inFolder: root.id) == expected)
    #expect(try catalog.mediaItemIDs(inFolder: child.id) == [try #require(try catalog.mediaItems(inFolder: child.id).first?.id)])
    #expect(try catalog.mediaItemIDs(inFolder: 999_999).isEmpty)

    let result = try GetFolderIDSnapshot(store: catalog).execute(folderID: root.id)
    #expect(result.folder.id == root.id)
    #expect(result.snapshot.folderID == root.id)
    #expect(result.snapshot.itemIDs == expected)

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try GetFolderIDSnapshot(store: catalog).execute(folderID: 999_999)
    }
}

@Test func fakeCatalogSatisfiesIDSnapshotContract() throws {
    try assertIDSnapshotContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesIDSnapshotContract() throws {
    try assertIDSnapshotContract(try CatalogDatabase(path: ":memory:"))
}

private struct CorruptIDStore: CatalogStore {
    let ids: [Int64]

    func rootFolder() throws -> RootFolder? { nil }
    func volume(matching identity: VolumeIdentity) throws -> Volume? { nil }
    func volume(id: Int64) throws -> Volume? { nil }
    func folder(id: Int64) throws -> Folder? {
        Folder(
            id: id,
            volumeID: 1,
            parentID: nil,
            path: try! RelativePath("Library"),
            indexState: .indexed
        )
    }
    func folders() throws -> [Folder] { [] }
    func folderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] { [:] }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] { [] }
    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] { ids }
    func activeIndexJob() throws -> IndexJob? { nil }
}

@Test func corruptStoredSnapshotIDsMapToInvalidStoredData() {
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetFolderIDSnapshot(store: CorruptIDStore(ids: [1, 1])).execute(folderID: 1)
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetFolderIDSnapshot(store: CorruptIDStore(ids: [1, 0])).execute(folderID: 1)
    }
}
