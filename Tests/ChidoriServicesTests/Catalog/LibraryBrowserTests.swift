import Testing
import CatalogDefaults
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
    path: String
) throws -> Folder {
    try catalog.upsertFolder(
        volumeID: parent.volumeID,
        parentID: parent.id,
        path: try RelativePath(path),
        foundBy: .other
    )
}

@Test func folderRowsAreOrderedParentFirstWithDepths() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let zebras = try addFolder(to: catalog, parent: try Folder(
        id: root.id,
        volumeID: root.volumeID,
        parentID: nil,
        path: root.path,
        indexState: root.indexState
    ), path: "Library/Zebras")
    let photos = try addFolder(to: catalog, parent: try Folder(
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
    let folder = try addFolder(to: catalog, parent: try Folder(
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

    // Two paths with the same key, which the catalog itself refuses to save.
    let duplicates = try CatalogDatabase(path: ":memory:")
    let duplicateRoot = try addRoot(to: duplicates)
    let photos = try duplicates.seedFolder(
        parentID: duplicateRoot.id,
        path: "Library/Photos",
        indexState: .notIndexed
    )
    let store = AddedFolderStore(base: duplicates, added: try Folder(
        id: photos.id + 1,
        volumeID: photos.volumeID,
        parentID: duplicateRoot.id,
        path: try RelativePath("Library/photos"),
        indexState: .notIndexed
    ))
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetLibraryFolders(store: store).execute()
    }
}

/// The real catalog, but with one more folder than it has.
private struct AddedFolderStore: CatalogStore {
    let base: CatalogDatabase
    let added: Folder

    func folders() throws -> [Folder] { try base.folders() + [added] }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func volume(matching identity: VolumeIdentity) throws -> Volume? { try base.volume(matching: identity) }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? { try base.folder(id: id) }
    func folderIndexStateCounts() throws -> [IndexState: Int] { try base.folderIndexStateCounts() }
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] { try base.chosenFolderIndexStateCounts() }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] { try base.mediaItems(inFolder: folderID) }
    func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] { try base.mediaItemIDs(inFolder: folderID) }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

private func photoDraft(
    folder: Folder,
    name: String
) throws -> MediaItemDraft {
    let path = try RelativePath(folder.path.displayPath + "/" + name)
    let metadata = TechnicalMetadata.photo(try PhotoMetadata(captureDate: 100, width: 10, height: 20))
    return try MediaItemDraft(
        volumeID: folder.volumeID,
        folderID: folder.id,
        kind: .photo,
        path: path,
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
        try photoDraft(folder: rootFolder, name: "b.jpg"),
        try photoDraft(folder: rootFolder, name: "a.jpg"),
    ])

    let contents = try GetFolderContentsPage(store: catalog).execute(folderID: root.id)
    #expect(contents.folder.id == root.id)
    #expect(contents.snapshot.itemIDs == contents.items.map(\.id))
    #expect(contents.items.map(\.displayName) == ["a.jpg", "b.jpg"])
    #expect(contents.items.allSatisfy { $0.kind == .photo })

    #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try GetFolderContentsPage(store: catalog).execute(folderID: 999)
    }
}
