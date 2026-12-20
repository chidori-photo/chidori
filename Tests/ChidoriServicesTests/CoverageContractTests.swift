import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func addCoverageRoot(
    to catalog: any CatalogWriter
) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try catalog.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
}

private func assertCoverageContract(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    #expect(try catalog.folderIndexStateCounts().isEmpty)
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try GetIndexCoverage(store: catalog).execute()
    }

    let root = try addCoverageRoot(to: catalog)
    #expect(try catalog.folderIndexStateCounts() == [.notIndexed: 1])
    let initial = try GetIndexCoverage(store: catalog).execute()
    #expect(initial.rootID == root.id)
    #expect(initial.indexedFolderCount == 0)
    #expect(initial.indexingFolderCount == 0)
    #expect(initial.staleFolderCount == 0)
    #expect(initial.notIndexedFolderCount == 1)
    #expect(initial.totalFolderCount == 1)
    #expect(initial.remainingFolderCount == 1)
    #expect(initial.isPartial)
    #expect(!initial.isComplete)
    #expect(!initial.hasActiveJob)
    #expect(initial.activeJob == nil)

    _ = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Indexing"),
        indexState: .indexing
    )
    _ = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/NotIndexed"),
        indexState: .notIndexed
    )
    let indexed = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Indexed"),
        indexState: .indexing
    )
    _ = try catalog.markFolderIndexed(folderID: indexed.id)
    _ = try catalog.seedFolder(
        parentID: root.id,
        path: "Library/Stale",
        indexState: .stale
    )

    #expect(try catalog.folderIndexStateCounts() == [
        .notIndexed: 2,
        .indexing: 1,
        .indexed: 1,
        .stale: 1,
    ])
    let mixed = try GetIndexCoverage(store: catalog).execute()
    #expect(mixed.indexedFolderCount == 1)
    #expect(mixed.indexingFolderCount == 1)
    #expect(mixed.staleFolderCount == 1)
    #expect(mixed.notIndexedFolderCount == 2)
    #expect(mixed.totalFolderCount == 5)
    #expect(mixed.remainingFolderCount == 4)
    #expect(mixed.isPartial)
    #expect(!mixed.isComplete)
    #expect(mixed.activeJob == nil)

    let scope = IndexScope.everything
    let plan = try scope.plan(rootID: root.id, folders: try catalog.folders())
    let job = try catalog.applyIndexScopePlan(plan, scope: scope)
    #expect(try catalog.folderIndexStateCounts() == [.indexing: 5])
    let queued = try GetIndexCoverage(store: catalog).execute()
    #expect(queued.indexingFolderCount == 5)
    #expect(queued.totalFolderCount == 5)
    #expect(queued.remainingFolderCount == 5)
    #expect(queued.isPartial)
    #expect(!queued.isComplete)
    #expect(queued.hasActiveJob)
    #expect(queued.activeJob == job)
}

@Test func fakeCatalogSatisfiesCoverageContract() throws {
    try assertCoverageContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesCoverageContract() throws {
    try assertCoverageContract(try CatalogDatabase(path: ":memory:"))
}
