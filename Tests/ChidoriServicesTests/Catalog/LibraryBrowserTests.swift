import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addRoot(to catalog: CatalogDatabase, path: String = "Library") throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

private func addFolder(
    to catalog: CatalogDatabase,
    parent: Folder,
    path: String,
    state: IndexState = .notIndexed
) throws -> Folder {
    try catalog.upsertFolder(
        volumeID: parent.volumeID,
        parentID: parent.id,
        path: try RelativePath(path),
        indexState: state
    )
}

@Test func folderRowsAreOrderedParentFirstWithDepths() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let zebras = try addFolder(to: catalog, parent: Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    ), path: "Library/Zebras")
    let photos = try addFolder(to: catalog, parent: Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    ), path: "Library/Photos")
    _ = try addFolder(to: catalog, parent: photos, path: "Library/Photos/2024")
    _ = try addFolder(to: catalog, parent: photos, path: "Library/Photos/1999")
    #expect(zebras.path.displayPath == "Library/Zebras")

    let rows = try GetLibraryFolders(store: catalog).execute()
    #expect(rows.map(\.folder.path.displayPath) == [
        "Library",
        "Library/Photos",
        "Library/Photos/1999",
        "Library/Photos/2024",
        "Library/Zebras",
    ])
    #expect(rows.map(\.depth) == [0, 1, 2, 2, 1])
}

@Test func folderRowsRequireRootAndRejectCorruptTrees() throws {
    let empty = try CatalogDatabase(path: ":memory:")
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try GetLibraryFolders(store: empty).execute()
    }

    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let folder = try addFolder(to: catalog, parent: Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    ), path: "Library/Photos")
    try catalog.write { db in
        try db.execute(
            sql: "UPDATE folders SET parent_id = ? WHERE id = ?",
            arguments: [folder.id, folder.id]
        )
    }
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetLibraryFolders(store: catalog).execute()
    }

    let duplicates = FakeCatalog()
    let duplicateRoot = try AddRootFolder(store: duplicates, writer: duplicates).execute(
        AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        )
    )
    _ = try duplicates.seedFolder(
        parentID: duplicateRoot.id,
        path: "Library/Photos",
        indexState: .notIndexed
    )
    _ = try duplicates.seedFolder(
        parentID: duplicateRoot.id,
        path: "Library/photos",
        indexState: .notIndexed
    )
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetLibraryFolders(store: duplicates).execute()
    }
}

private func photoDraft(
    folder: Folder,
    name: String,
    key: Int64
) throws -> MediaItemDraft {
    let path = try RelativePath(folder.path.displayPath + "/" + name)
    let metadata = TechnicalMetadata.photo(try PhotoMetadata(captureDate: 100, width: 10, height: 20))
    return try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: .photo,
        path: path,
        randomKey: try #require(RandomKey(key)),
        metadata: metadata,
        fileSize: 100,
        modifiedAt: 1_000,
        dateAdded: 2_000
    )
}

@Test func folderContentsReturnSortedItemsAndTypedMissingErrors() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let rootFolder = try #require(try catalog.folder(id: root.id))
    try catalog.upsertMediaItems([
        try photoDraft(folder: rootFolder, name: "b.jpg", key: 2),
        try photoDraft(folder: rootFolder, name: "a.jpg", key: 1),
    ])

    let contents = try GetFolderContents(store: catalog).execute(folderID: root.id)
    #expect(contents.folder.id == root.id)
    #expect(contents.items.map(\.displayName) == ["a.jpg", "b.jpg"])
    #expect(contents.items.allSatisfy { $0.kind == .photo })

    #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try GetFolderContents(store: catalog).execute(folderID: 999)
    }
}
