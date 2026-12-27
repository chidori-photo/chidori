// Covers features/indexing/index-coverage.feature.
import Testing
import CatalogDefaults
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
        foundBy: .indexJob
    )
    _ = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/NotIndexed"),
        foundBy: .other
    )
    let indexed = try catalog.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Indexed"),
        foundBy: .indexJob
    )
    _ = try catalog.markFolderIndexed(folderID: indexed.id, checkedAt: 1_000)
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

    // Completing the job after every covered folder is indexed clears the
    // active job and makes coverage complete.
    let running = try #require(try catalog.startNextIndexJob())
    #expect(running.status == .running)
    let allFolders = try catalog.folders()
    for folder in allFolders {
        _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
    }
    let completed = try #require(try catalog.completeActiveIndexJob())
    #expect(completed.status == .completed)
    #expect(try catalog.folderIndexStateCounts() == [.indexed: 5])
    let completeCoverage = try GetIndexCoverage(store: catalog).execute()
    #expect(completeCoverage.activeJob == nil)
    #expect(completeCoverage.indexedFolderCount == 5)
    #expect(completeCoverage.remainingFolderCount == 0)
    #expect(!completeCoverage.isPartial)
    #expect(completeCoverage.isComplete)
    #expect(!completeCoverage.hasActiveJob)

    // An interrupted requeue exposes the active job as interrupted and its
    // in-progress folders as stale.
    let requeueScope = IndexScope.everything
    let requeuePlan = try requeueScope.plan(
        rootID: root.id,
        folders: try catalog.folders()
    )
    _ = try catalog.applyIndexScopePlan(requeuePlan, scope: requeueScope)
    _ = try catalog.startNextIndexJob()
    let interrupted = try #require(try catalog.interruptActiveIndexJob())
    #expect(interrupted.status == .interrupted)
    let interruptedCoverage = try GetIndexCoverage(store: catalog).execute()
    #expect(interruptedCoverage.activeJob == interrupted)
    #expect(interruptedCoverage.staleFolderCount == 5)
    #expect(interruptedCoverage.indexingFolderCount == 0)
    #expect(interruptedCoverage.remainingFolderCount == 5)
    #expect(interruptedCoverage.isPartial)
    #expect(!interruptedCoverage.isComplete)
    #expect(interruptedCoverage.hasActiveJob)
}

private struct MismatchedJobStore: CatalogStore {
    let rootID: Int64

    func rootFolder() throws -> RootFolder? {
        RootFolder(
            id: rootID,
            volumeID: 1,
            path: try RelativePath("Library"),
            indexState: .notIndexed
        )
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        nil
    }

    func volume(id: Int64) throws -> Volume? {
        nil
    }

    func folder(id: Int64) throws -> Folder? {
        nil
    }

    func folders() throws -> [Folder] {
        [try Folder(
            id: rootID, volumeID: 1, parentID: nil, path: try RelativePath("Library"), indexState: .notIndexed)]
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        [.indexed: 1]
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        [.indexed: 1]
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        []
    }

    func activeIndexJob() throws -> IndexJob? {
        IndexJob(id: 1, rootID: rootID + 1, scope: .everything, status: .queued)
    }
}

@Test func coverageMapsMismatchedActiveJobRootToInvalidStoredData() {
    let store = MismatchedJobStore(rootID: 1)
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetIndexCoverage(store: store).execute()
    }
}

@Test func fakeCatalogSatisfiesCoverageContract() throws {
    try assertCoverageContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesCoverageContract() throws {
    try assertCoverageContract(try CatalogDatabase(path: ":memory:"))
}
