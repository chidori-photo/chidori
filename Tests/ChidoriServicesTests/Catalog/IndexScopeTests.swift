import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addRoot(to catalog: CatalogDatabase, path: String = "Library") throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let command = AddRootFolderCommand(
        volumeIdentity: identity,
        rootPath: try RelativePath(path)
    )
    return try catalog.addRootFolder(command)
}

private func folderState(_ id: Int64, in catalog: CatalogDatabase) throws -> IndexState? {
    try catalog.folders().first(where: { $0.id == id })?.indexState
}

@Test func choosingScopeWithoutRootIsRejected() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try choose.execute(.everything)
    }
}

@Test func selectingFolderScopeMarksOnlySelectedSubtree() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/2024", indexState: .notIndexed)
    let grandchild = try catalog.seedFolder(
        parentID: child.id,
        path: "Library/2024/Trip",
        indexState: .notIndexed
    )
    let sibling = try catalog.seedFolder(parentID: root.id, path: "Library/Other", indexState: .notIndexed)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    let plan = try choose.execute(try IndexScope.folders([child.id]))

    #expect(plan.coveredFolderIDs == [child.id, grandchild.id])
    #expect(plan.changes == [
        FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: grandchild.id, from: .notIndexed, to: .indexing),
    ])
    #expect(try folderState(root.id, in: catalog) == .notIndexed)
    #expect(try folderState(child.id, in: catalog) == .indexing)
    #expect(try folderState(grandchild.id, in: catalog) == .indexing)
    #expect(try folderState(sibling.id, in: catalog) == .notIndexed)
}

@Test func choosingUnknownFolderLeavesCatalogUnchanged() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/2024", indexState: .notIndexed)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    #expect(throws: CatalogError.folderNotFound(999)) {
        _ = try choose.execute(try IndexScope.folders([999]))
    }
    #expect(try folderState(root.id, in: catalog) == .notIndexed)
    #expect(try folderState(child.id, in: catalog) == .notIndexed)
    #expect(try catalog.rootFolder()?.indexState == .notIndexed)
}

@Test func everythingScopeTransitionsKnownFoldersAndLeavesIndexingAlone() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/2024", indexState: .indexed)
    let stale = try catalog.seedFolder(parentID: root.id, path: "Library/Old", indexState: .stale)
    let live = try catalog.seedFolder(parentID: root.id, path: "Library/Live", indexState: .indexing)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    let plan = try choose.execute(.everything)

    #expect(plan.coveredFolderIDs == [root.id, child.id, stale.id, live.id])
    #expect(plan.changes == [
        FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: child.id, from: .indexed, to: .indexing),
        FolderIndexChange(folderID: stale.id, from: .stale, to: .indexing),
    ])
    #expect(try folderState(live.id, in: catalog) == .indexing)
    #expect(try catalog.rootFolder()?.indexState == .indexing)
}
