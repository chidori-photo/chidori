// Covers features/indexing/index-jobs.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func folderState(_ id: Int64, in catalog: any CatalogStore) throws -> IndexState? {
    try catalog.folders().first(where: { $0.id == id })?.indexState
}

private func addRoot(to catalog: any CatalogWriter, path: String = "Library") throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    return try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

private func assertQueueLifecycle(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try catalog.startNextIndexJob() == nil)
    #expect(try catalog.interruptActiveIndexJob() == nil)
    #expect(try catalog.completeActiveIndexJob() == nil)

    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/2024", indexState: .notIndexed)
    let grandchild = try catalog.seedFolder(
        parentID: child.id,
        path: "Library/2024/Trip",
        indexState: .notIndexed
    )
    let sibling = try catalog.seedFolder(parentID: root.id, path: "Library/Videos", indexState: .notIndexed)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    let childScope = try IndexScope.folders([child.id])
    let plan = try choose.execute(childScope)
    #expect(plan.coveredFolderIDs == [child.id, grandchild.id])

    let queued = try #require(try catalog.activeIndexJob())
    #expect(queued.id > 0)
    #expect(queued.rootID == root.id)
    #expect(queued.scope == childScope)
    #expect(queued.status == .queued)

    #expect(try folderState(child.id, in: catalog) == .indexing)
    #expect(try folderState(grandchild.id, in: catalog) == .indexing)
    #expect(try folderState(root.id, in: catalog) == .notIndexed)
    #expect(try folderState(sibling.id, in: catalog) == .notIndexed)

    #expect(throws: CatalogError.indexJobAlreadyActive) {
        _ = try choose.execute(.everything)
    }
    #expect(try catalog.activeIndexJob() == queued)
    #expect(try folderState(root.id, in: catalog) == .notIndexed)

    let running = try #require(try catalog.startNextIndexJob())
    #expect(running.id == queued.id)
    #expect(running.status == .running)
    #expect(try catalog.startNextIndexJob() == nil)

    let indexedChild = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)
    #expect(indexedChild.indexState == .indexed)
    #expect(try catalog.activeIndexJob()?.status == .running)

    #expect(throws: CatalogError.indexScopeIncomplete) {
        _ = try catalog.completeActiveIndexJob()
    }
    #expect(try catalog.activeIndexJob()?.status == .running)

    let indexedGrandchild = try catalog.markFolderIndexed(folderID: grandchild.id, checkedAt: 1_000)
    #expect(indexedGrandchild.indexState == .indexed)
    let completed = try #require(try catalog.completeActiveIndexJob())
    #expect(completed.status == .completed)
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try catalog.completeActiveIndexJob() == nil)
    #expect(try folderState(sibling.id, in: catalog) == .notIndexed)

    let nextPlan = try choose.execute(try IndexScope.folders([sibling.id]))
    #expect(nextPlan.coveredFolderIDs == [sibling.id])
    let nextJob = try #require(try catalog.activeIndexJob())
    #expect(nextJob.id > queued.id)
    #expect(nextJob.status == .queued)
}

@Test func fakeCatalogSatisfiesQueueLifecycle() throws {
    try assertQueueLifecycle(FakeCatalog())
}

@Test func grdbCatalogSatisfiesQueueLifecycle() throws {
    try assertQueueLifecycle(try CatalogDatabase(path: ":memory:"))
}

private func assertInterruptAndResume(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)
    let grandchild = try catalog.seedFolder(parentID: child.id, path: "Library/A/B", indexState: .notIndexed)
    let sibling = try catalog.seedFolder(parentID: root.id, path: "Library/C", indexState: .notIndexed)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    _ = try choose.execute(.everything)
    let queued = try #require(try catalog.activeIndexJob())
    #expect(queued.scope == .everything)

    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)

    let interrupted = try #require(try catalog.interruptActiveIndexJob())
    #expect(interrupted.id == queued.id)
    #expect(interrupted.status == .interrupted)
    #expect(try catalog.activeIndexJob()?.status == .interrupted)
    #expect(try catalog.interruptActiveIndexJob() == nil)

    // None of the unfinished folders was ever indexed.
    #expect(try folderState(root.id, in: catalog) == .notIndexed)
    #expect(try folderState(child.id, in: catalog) == .indexed)
    #expect(try folderState(grandchild.id, in: catalog) == .notIndexed)
    #expect(try folderState(sibling.id, in: catalog) == .notIndexed)

    let resumed = try #require(try catalog.startNextIndexJob())
    #expect(resumed.id == queued.id)
    #expect(resumed.status == .running)
    #expect(try folderState(root.id, in: catalog) == .indexing)
    #expect(try folderState(child.id, in: catalog) == .indexed)
    #expect(try folderState(grandchild.id, in: catalog) == .indexing)
    #expect(try folderState(sibling.id, in: catalog) == .indexing)

    for id in [root.id, grandchild.id, sibling.id] {
        _ = try catalog.markFolderIndexed(folderID: id, checkedAt: 1_000)
    }
    let completed = try #require(try catalog.completeActiveIndexJob())
    #expect(completed.status == .completed)
    #expect(try catalog.activeIndexJob() == nil)
}

@Test func fakeCatalogInterruptsAndResumesJob() throws {
    try assertInterruptAndResume(FakeCatalog())
}

@Test func grdbCatalogInterruptsAndResumesJob() throws {
    try assertInterruptAndResume(try CatalogDatabase(path: ":memory:"))
}

private func assertFolderMarkErrors(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)

    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .indexed)) {
        _ = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)
    }
    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try catalog.markFolderIndexed(folderID: 999_999, checkedAt: 1_000)
    }
    #expect(try folderState(child.id, in: catalog) == .notIndexed)
}

@Test func fakeCatalogRejectsInvalidFolderIndexMark() throws {
    try assertFolderMarkErrors(FakeCatalog())
}

@Test func grdbCatalogRejectsInvalidFolderIndexMark() throws {
    try assertFolderMarkErrors(try CatalogDatabase(path: ":memory:"))
}

private func assertScopeMustBeCoveredByPlan(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)
    let sibling = try catalog.seedFolder(parentID: root.id, path: "Library/B", indexState: .notIndexed)
    let grandchild = try catalog.seedFolder(
        parentID: child.id,
        path: "Library/A/G",
        indexState: .notIndexed
    )

    // Selected folder is not in the plan.
    let rootOnlyPlan = IndexScopePlan(
        coveredFolderIDs: [root.id],
        changes: [FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexing)]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(rootOnlyPlan, scope: try IndexScope.folders([child.id]))
    }

    // Plan covers an unselected sibling: must not silently index it.
    let extraSiblingPlan = IndexScopePlan(
        coveredFolderIDs: [child.id, sibling.id],
        changes: [
            FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
            FolderIndexChange(folderID: sibling.id, from: .notIndexed, to: .indexing),
        ]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(extraSiblingPlan, scope: try IndexScope.folders([child.id]))
    }

    // Plan omits a known descendant that the scope covers.
    let missingDescendantPlan = IndexScopePlan(
        coveredFolderIDs: [child.id],
        changes: [FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing)]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(missingDescendantPlan, scope: try IndexScope.folders([child.id]))
    }

    // Exact coverage but one covered folder has no planned change.
    let missingChangePlan = IndexScopePlan(
        coveredFolderIDs: [root.id, child.id, sibling.id, grandchild.id],
        changes: [
            FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexing),
            FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
            FolderIndexChange(folderID: sibling.id, from: .notIndexed, to: .indexing),
        ]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(missingChangePlan, scope: .everything)
    }

    // Everything scope with a partial plan.
    let partialEverythingPlan = IndexScopePlan(
        coveredFolderIDs: [root.id],
        changes: [FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexing)]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(partialEverythingPlan, scope: .everything)
    }

    #expect(try catalog.activeIndexJob() == nil)
    for folderID in [root.id, child.id, sibling.id, grandchild.id] {
        #expect(try folderState(folderID, in: catalog) == .notIndexed)
    }
}

@Test func fakeCatalogRejectsScopeOutsidePlan() throws {
    try assertScopeMustBeCoveredByPlan(FakeCatalog())
}

@Test func grdbCatalogRejectsScopeOutsidePlan() throws {
    try assertScopeMustBeCoveredByPlan(try CatalogDatabase(path: ":memory:"))
}

private func assertResumeIndexesNewDescendants(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let root = try addRoot(to: catalog)
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)

    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    _ = try choose.execute(try IndexScope.folders([child.id]))
    _ = try catalog.startNextIndexJob()
    _ = try catalog.interruptActiveIndexJob()

    // A descendant discovered while the job was interrupted is covered by the
    // selected subtree; resuming must bring it into indexing.
    let discovered = try catalog.seedFolder(parentID: child.id, path: "Library/A/New", indexState: .notIndexed)
    _ = try catalog.startNextIndexJob()
    #expect(try folderState(discovered.id, in: catalog) == .indexing)

    _ = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)
    _ = try catalog.markFolderIndexed(folderID: discovered.id, checkedAt: 1_000)
    #expect(try catalog.completeActiveIndexJob()?.status == .completed)

    // A descendant discovered while a queued job waits for its turn is covered too.
    _ = try choose.execute(.everything)
    let queuedDiscovery = try catalog.seedFolder(
        parentID: root.id,
        path: "Library/A/Queued",
        indexState: .notIndexed
    )
    _ = try catalog.startNextIndexJob()
    #expect(try folderState(queuedDiscovery.id, in: catalog) == .indexing)

    let allFolders = try catalog.folders()
    for folder in allFolders where folder.indexState == .indexing {
        _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
    }
    #expect(try catalog.completeActiveIndexJob()?.status == .completed)
}

@Test func fakeCatalogResumeIndexesNewDescendants() throws {
    try assertResumeIndexesNewDescendants(FakeCatalog())
}

@Test func grdbCatalogResumeIndexesNewDescendants() throws {
    try assertResumeIndexesNewDescendants(try CatalogDatabase(path: ":memory:"))
}
