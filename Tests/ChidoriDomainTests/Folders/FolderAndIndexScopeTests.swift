import Testing
@testable import ChidoriDomain

private func folder(
    id: Int64,
    parentID: Int64?,
    path: String,
    state: IndexState = .notIndexed
) throws -> Folder {
    Folder(
        id: id,
        volumeID: 1,
        parentID: parentID,
        path: try RelativePath(path),
        indexState: state
    )
}

@Test func folderExposesDisplayNameAndRootFlag() throws {
    let root = try folder(id: 1, parentID: nil, path: "Library")
    let child = try folder(id: 2, parentID: 1, path: "Library/2024")
    #expect(root.displayName == "Library")
    #expect(root.isRoot)
    #expect(child.displayName == "2024")
    #expect(!child.isRoot)
}

@Test func folderTransitionAppliesLegalChangeAndRejectsIllegalChange() throws {
    var folder = try folder(id: 2, parentID: 1, path: "Library/2024")
    #expect(throws: CatalogError.invalidIndexTransition(from: .notIndexed, to: .indexed)) {
        try folder.transitionIndexState(to: .indexed)
    }
    #expect(folder.indexState == .notIndexed)

    try folder.transitionIndexState(to: .indexing)
    #expect(folder.indexState == .indexing)

    try folder.transitionIndexState(to: .stale)
    #expect(folder.indexState == .stale)
}

@Test func scopeRejectsEmptyOrNonPositiveSelections() {
    #expect(throws: CatalogError.invalidIndexScope) {
        _ = try IndexScope.folders([])
    }
    #expect(throws: CatalogError.invalidIndexScope) {
        _ = try IndexScope.folders([0])
    }
    #expect(throws: CatalogError.invalidIndexScope) {
        _ = try IndexScope.folders([-2])
    }
}

@Test func scopeStoresDeduplicatedSelectedFolderIDs() throws {
    let scope = try IndexScope.folders([2, 2, 3])
    #expect(!scope.isEverything)
    #expect(scope.selectedFolderIDs == [2, 3])
    #expect(IndexScope.everything.isEverything)
    #expect(IndexScope.everything.selectedFolderIDs.isEmpty)
}

@Test func everythingScopeMarksAllKnownFoldersWithoutIllegalTransitions() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024"),
        try folder(id: 3, parentID: 2, path: "Library/2024/Trip", state: .indexed),
        try folder(id: 4, parentID: 1, path: "Library/Other", state: .stale),
        try folder(id: 5, parentID: 1, path: "Library/Live", state: .indexing),
    ]

    let plan = try IndexScope.everything.plan(rootID: 1, folders: folders)
    #expect(plan.coveredFolderIDs == [1, 2, 3, 4, 5])
    #expect(plan.changes == [
        FolderIndexChange(folderID: 1, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: 2, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: 3, from: .indexed, to: .indexing),
        FolderIndexChange(folderID: 4, from: .stale, to: .indexing),
    ])
}

@Test func selectedFolderScopeCoversOnlyItsKnownDescendants() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024"),
        try folder(id: 3, parentID: 2, path: "Library/2024/Trip", state: .indexed),
        try folder(id: 4, parentID: 1, path: "Library/Other"),
        try folder(id: 5, parentID: 4, path: "Library/Other/Old", state: .stale),
    ]

    let plan = try IndexScope.folders([2]).plan(rootID: 1, folders: folders)
    #expect(plan.coveredFolderIDs == [2, 3])
    #expect(plan.changes == [
        FolderIndexChange(folderID: 2, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: 3, from: .indexed, to: .indexing),
    ])
}

@Test func selectedFolderAlreadyIndexingProducesNoChange() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024", state: .indexing),
    ]

    let plan = try IndexScope.folders([2]).plan(rootID: 1, folders: folders)
    #expect(plan.coveredFolderIDs == [2])
    #expect(plan.changes.isEmpty)
}

@Test func scopeRejectsUnknownFolderAndMissingRoot() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
    ]

    #expect(throws: CatalogError.folderNotFound(99)) {
        _ = try IndexScope.folders([99]).plan(rootID: 1, folders: folders)
    }
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try IndexScope.everything.plan(rootID: 7, folders: folders)
    }
}

@Test func scopeRejectsCorruptFolderTrees() throws {
    let cyclic = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 3, path: "Library/A"),
        try folder(id: 3, parentID: 2, path: "Library/B"),
    ]
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try IndexScope.everything.plan(rootID: 1, folders: cyclic)
    }

    let duplicateIDs = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/A"),
        try folder(id: 2, parentID: 1, path: "Library/B"),
    ]
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try IndexScope.everything.plan(rootID: 1, folders: duplicateIDs)
    }
}

@Test func remainingScopeSkipsIndexedFoldersAndTransitionsOnlyUnfinishedOnes() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024", state: .indexed),
        try folder(id: 3, parentID: 2, path: "Library/2024/Trip", state: .stale),
        try folder(id: 4, parentID: 1, path: "Library/Other", state: .notIndexed),
        try folder(id: 5, parentID: 1, path: "Library/Live", state: .indexing),
    ]

    let plan = try IndexScope.everything.planRemaining(rootID: 1, folders: folders)
    #expect(plan.coveredFolderIDs == [1, 2, 3, 4, 5])
    #expect(plan.changes == [
        FolderIndexChange(folderID: 1, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: 3, from: .stale, to: .indexing),
        FolderIndexChange(folderID: 4, from: .notIndexed, to: .indexing),
    ])
    // A remaining plan leaves already indexed folders untouched, and the
    // adapter-facing validator must accept that shape.
    try plan.validate(for: .everything, rootID: 1, folders: folders)
}

@Test func remainingScopeOfSelectedFolderOnlyCoversItsSubtree() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024"),
        try folder(id: 3, parentID: 2, path: "Library/2024/Trip", state: .indexed),
        try folder(id: 4, parentID: 1, path: "Library/Other"),
    ]
    let plan = try IndexScope.folders([2]).planRemaining(rootID: 1, folders: folders)
    #expect(plan.coveredFolderIDs == [2, 3])
    #expect(plan.changes == [
        FolderIndexChange(folderID: 2, from: .notIndexed, to: .indexing),
    ])
}

@Test func scopeCoveredFolderIDsMatchesPlanCoverage() throws {
    let folders = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/2024"),
        try folder(id: 3, parentID: 2, path: "Library/2024/Trip", state: .indexed),
        try folder(id: 4, parentID: 1, path: "Library/Other", state: .stale),
        try folder(id: 5, parentID: 1, path: "Library/Live", state: .indexing),
    ]
    #expect(try IndexScope.everything.coveredFolderIDs(rootID: 1, folders: folders) == [1, 2, 3, 4, 5])
    #expect(try IndexScope.folders([2]).coveredFolderIDs(rootID: 1, folders: folders) == [2, 3])
    #expect(throws: CatalogError.folderNotFound(99)) {
        _ = try IndexScope.folders([99]).coveredFolderIDs(rootID: 1, folders: folders)
    }
}

@Test func scopeRejectsMultipleRootsSelfParentAndNonRootRootID() throws {
    let multipleRoots = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: nil, path: "Other"),
    ]
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try IndexScope.everything.plan(rootID: 1, folders: multipleRoots)
    }

    let selfParent = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 2, path: "Library/A"),
    ]
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try IndexScope.everything.plan(rootID: 1, folders: selfParent)
    }

    let nonRoot = [
        try folder(id: 1, parentID: nil, path: "Library"),
        try folder(id: 2, parentID: 1, path: "Library/A"),
    ]
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try IndexScope.everything.plan(rootID: 2, folders: nonRoot)
    }
}
