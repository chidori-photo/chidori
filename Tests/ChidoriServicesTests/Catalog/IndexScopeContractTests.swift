// Covers features/catalog/index-scope.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func state(of folderID: Int64, in catalog: any CatalogStore) throws -> IndexState? {
    try catalog.folders().first(where: { $0.id == folderID })?.indexState
}

private func assertIndexScopeContract(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try choose.execute(.everything)
    }

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/2024", indexState: .notIndexed)
    let grandchild = try catalog.seedFolder(
        parentID: child.id,
        path: "Library/2024/Trip",
        indexState: .indexed
    )
    let sibling = try catalog.seedFolder(parentID: root.id, path: "Library/Other", indexState: .notIndexed)
    let stale = try catalog.seedFolder(parentID: sibling.id, path: "Library/Other/Old", indexState: .stale)
    let live = try catalog.seedFolder(parentID: root.id, path: "Library/Live", indexState: .indexing)

    #expect(try catalog.folders().map(\.id) == catalog.folders().map(\.id).sorted())

    let selectedPlan = try choose.execute(try IndexScope.folders([child.id]))
    #expect(selectedPlan.coveredFolderIDs == [child.id, grandchild.id])
    #expect(selectedPlan.changes == [
        FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: grandchild.id, from: .indexed, to: .indexing),
    ])
    #expect(try state(of: root.id, in: catalog) == .notIndexed)
    #expect(try state(of: child.id, in: catalog) == .indexing)
    #expect(try state(of: grandchild.id, in: catalog) == .indexing)
    #expect(try state(of: sibling.id, in: catalog) == .notIndexed)
    #expect(try state(of: stale.id, in: catalog) == .stale)
    #expect(try state(of: live.id, in: catalog) == .indexing)
    #expect(try catalog.rootFolder()?.indexState == .notIndexed)

    #expect(throws: CatalogError.folderNotFound(999_999)) {
        _ = try choose.execute(try IndexScope.folders([999_999]))
    }
    #expect(try state(of: sibling.id, in: catalog) == .notIndexed)

    // Finish the first job before starting another explicit scope.
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: child.id, checkedAt: 1_000)
    _ = try catalog.markFolderIndexed(folderID: grandchild.id, checkedAt: 1_000)
    _ = try catalog.completeActiveIndexJob()

    let everythingPlan = try choose.execute(.everything)
    #expect(everythingPlan.coveredFolderIDs == [root.id, child.id, grandchild.id, sibling.id, stale.id, live.id])
    #expect(try catalog.activeIndexJob()?.scope == .everything)
    #expect(try state(of: root.id, in: catalog) == .indexing)
    #expect(try state(of: child.id, in: catalog) == .indexing)
    #expect(try state(of: grandchild.id, in: catalog) == .indexing)
    #expect(try state(of: sibling.id, in: catalog) == .indexing)
    #expect(try state(of: stale.id, in: catalog) == .indexing)
    #expect(try state(of: live.id, in: catalog) == .indexing)
    #expect(try catalog.rootFolder()?.indexState == .indexing)

    // Complete everything, then selecting an already-indexed folder is a rescan.
    _ = try catalog.startNextIndexJob()
    for id in [root.id, child.id, grandchild.id, sibling.id, stale.id, live.id] {
        _ = try catalog.markFolderIndexed(folderID: id, checkedAt: 1_000)
    }
    _ = try catalog.completeActiveIndexJob()

    let rescanPlan = try choose.execute(try IndexScope.folders([live.id]))
    #expect(rescanPlan.coveredFolderIDs == [live.id])
    #expect(rescanPlan.changes == [
        FolderIndexChange(folderID: live.id, from: .indexed, to: .indexing),
    ])
    #expect(try state(of: live.id, in: catalog) == .indexing)
}

@Test func fakeCatalogSatisfiesIndexScopeContract() throws {
    try assertIndexScopeContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesIndexScopeContract() throws {
    try assertIndexScopeContract(try CatalogDatabase(path: ":memory:"))
}

private func assertPlanConflictRollsBack(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let first = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)
    let second = try catalog.seedFolder(parentID: root.id, path: "Library/B", indexState: .indexed)

    let scope = try IndexScope.folders([first.id, second.id])
    let plan = IndexScopePlan(
        coveredFolderIDs: [first.id, second.id],
        changes: [
            FolderIndexChange(folderID: first.id, from: .notIndexed, to: .indexing),
            FolderIndexChange(folderID: second.id, from: .notIndexed, to: .indexing),
        ]
    )

    #expect(throws: CatalogError.indexStateConflict(
        folderID: second.id,
        expected: .notIndexed,
        actual: .indexed
    )) {
        _ = try catalog.applyIndexScopePlan(plan, scope: scope)
    }
    #expect(try state(of: first.id, in: catalog) == .notIndexed)
    #expect(try state(of: second.id, in: catalog) == .indexed)
    #expect(try catalog.activeIndexJob() == nil)
}

@Test func fakeCatalogPlanConflictRollsBack() throws {
    try assertPlanConflictRollsBack(FakeCatalog())
}

@Test func grdbCatalogPlanConflictRollsBack() throws {
    try assertPlanConflictRollsBack(try CatalogDatabase(path: ":memory:"))
}

private func assertIllegalPlanTransitionIsRejected(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let plan = IndexScopePlan(
        coveredFolderIDs: [root.id],
        changes: [
            FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexed),
        ]
    )

    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .indexed)) {
        _ = try catalog.applyIndexScopePlan(plan, scope: .everything)
    }
    #expect(try state(of: root.id, in: catalog) == .notIndexed)
}

@Test func fakeCatalogRejectsIllegalPlanTransition() throws {
    try assertIllegalPlanTransitionIsRejected(FakeCatalog())
}

@Test func grdbCatalogRejectsIllegalPlanTransition() throws {
    try assertIllegalPlanTransitionIsRejected(try CatalogDatabase(path: ":memory:"))
}

private func assertPlanErrorPrecedence(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let missingIllegal = IndexScopePlan(
        coveredFolderIDs: [999],
        changes: [
            FolderIndexChange(folderID: 999, from: .notIndexed, to: .indexed),
        ]
    )
    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .indexed)) {
        _ = try catalog.applyIndexScopePlan(missingIllegal, scope: .everything)
    }

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let indexed = try catalog.seedFolder(parentID: root.id, path: "Library/Indexed", indexState: .indexed)
    let existingIllegal = IndexScopePlan(
        coveredFolderIDs: [indexed.id],
        changes: [
            FolderIndexChange(folderID: indexed.id, from: .notIndexed, to: .indexed),
        ]
    )
    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .indexed)) {
        _ = try catalog.applyIndexScopePlan(existingIllegal, scope: .everything)
    }
    #expect(try state(of: indexed.id, in: catalog) == .indexed)
}

@Test func fakeCatalogUsesTransitionErrorPrecedence() throws {
    try assertPlanErrorPrecedence(FakeCatalog())
}

@Test func grdbCatalogUsesTransitionErrorPrecedence() throws {
    try assertPlanErrorPrecedence(try CatalogDatabase(path: ":memory:"))
}

private func assertMalformedPlanRejected(
    _ catalog: any CatalogStore & CatalogWriter & FolderTestSeeding
) throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try catalog.addRootFolder(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let child = try catalog.seedFolder(parentID: root.id, path: "Library/A", indexState: .notIndexed)

    let duplicateChange = IndexScopePlan(
        coveredFolderIDs: [child.id],
        changes: [
            FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
            FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
        ]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(duplicateChange, scope: .everything)
    }

    let uncoveredChange = IndexScopePlan(
        coveredFolderIDs: [root.id],
        changes: [
            FolderIndexChange(folderID: child.id, from: .notIndexed, to: .indexing),
        ]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(uncoveredChange, scope: .everything)
    }

    let nonIndexingTarget = IndexScopePlan(
        coveredFolderIDs: [root.id],
        changes: [
            FolderIndexChange(folderID: root.id, from: .indexing, to: .indexed),
        ]
    )
    #expect(throws: CatalogError.invalidIndexScopePlan) {
        _ = try catalog.applyIndexScopePlan(nonIndexingTarget, scope: .everything)
    }

    #expect(try state(of: root.id, in: catalog) == .notIndexed)
    #expect(try state(of: child.id, in: catalog) == .notIndexed)
}

@Test func fakeCatalogRejectsMalformedPlans() throws {
    try assertMalformedPlanRejected(FakeCatalog())
}

@Test func grdbCatalogRejectsMalformedPlans() throws {
    try assertMalformedPlanRejected(try CatalogDatabase(path: ":memory:"))
}
