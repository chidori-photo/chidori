// Covers which facts about a folder fit together, in features/catalog/catalog-schema.feature.
import Testing
import ChidoriDomain

private func folder(
    id: Int64 = 2,
    in parentID: Int64? = 1,
    volumeID: Int64 = 1,
    _ state: IndexState = .notIndexed,
    lastCheckedAt: Int64? = 5,
    failure: FolderFailure? = nil,
    isMissing: Bool = false,
    otherName: String? = nil,
    subfoldersKnown: Bool = false
) throws -> Folder {
    try Folder(
        id: id,
        volumeID: volumeID,
        parentID: parentID,
        path: try RelativePath(id == 1 ? "Library" : "Library/Trip"),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure,
        isMissing: isMissing,
        otherName: otherName,
        subfoldersKnown: subfoldersKnown
    )
}

@Test func onlyAFolderThatIsNeitherIndexingNorIndexedHasAProblem() throws {
    for state in [IndexState.notIndexed, .stale] {
        #expect(try folder(state, failure: .unreadable).failure == .unreadable)
        #expect(try folder(state, isMissing: true).isMissing)
        #expect(try folder(state, failure: .timedOut, isMissing: true).failure == .timedOut)
    }
    for state in [IndexState.indexing, .indexed] {
        #expect(throws: Never.self) { try folder(state) }
        #expect(throws: CatalogError.invalidFolder) { try folder(state, failure: .unreadable) }
        #expect(throws: CatalogError.invalidFolder) { try folder(state, isMissing: true) }
    }
}

@Test func indexedFolderWasCheckedAtSomeTime() throws {
    #expect(throws: CatalogError.invalidFolder) { try folder(.indexed, lastCheckedAt: nil) }
    for state in [IndexState.notIndexed, .indexing, .stale] {
        #expect(try folder(state, lastCheckedAt: nil).lastCheckedAt == nil)
    }
}

@Test func onlyFolderOneIsTheRootFolder() throws {
    #expect(try folder(id: 1, in: nil).isRoot)
    #expect(throws: CatalogError.invalidFolder) { try folder(id: 2, in: nil) }
    #expect(throws: CatalogError.invalidFolder) { try folder(id: 1, in: 2) }
}

@Test func folderHasAValidIDAndIsNotInsideItself() throws {
    #expect(try folder(id: 3, in: 2).parentID == 2)
    for (id, parentID) in [(0, 1), (-2, 1), (2, 0), (2, -1), (2, 2)] as [(Int64, Int64)] {
        #expect(throws: CatalogError.invalidFolder) { try folder(id: id, in: parentID) }
    }
    #expect(throws: CatalogError.invalidFolder) { try folder(volumeID: 0) }
}

@Test func rootFolderIsNeverMissing() {
    #expect(throws: CatalogError.invalidFolder) { try folder(id: 1, in: nil, isMissing: true) }
}

@Test func folderSecondNameIsAnotherSpellingOfTheSameName() throws {
    #expect(try folder(otherName: "trip").otherName == "trip")
    var renamed = try folder()
    try renamed.updateNames(path: try RelativePath("Library/Trip"), otherName: "trip")
    #expect(renamed.otherName == "trip")
    let known = try folder(otherName: "trip")
    for otherName in ["", "other", "Trip", "Library/trip"] {
        // Dropped, not refused: with one such row in the catalog, no folder could be read.
        #expect(try folder(otherName: otherName).otherName == nil)
        var folder = known
        #expect(throws: CatalogError.invalidFolder) {
            try folder.updateNames(path: known.path, otherName: otherName)
        }
        #expect(folder == known)
    }
}

@Test func missingFolderHasNoSecondName() throws {
    let folder = try folder(isMissing: true, otherName: "trip")
    #expect(folder.isMissing && folder.otherName == nil)
}

@Test func folderIsListedOnlyWithTheSameSpellingAndSecondName() throws {
    let named = try folder(otherName: "trip")
    #expect(try named.isListed(as: RelativePath("Library/Trip"), otherName: "trip"))
    #expect(try !named.isListed(as: RelativePath("Library/Trip"), otherName: nil))
    #expect(try !named.isListed(as: RelativePath("Library/TRIP"), otherName: "trip"))

    let plain = try folder()
    #expect(try plain.isListed(as: RelativePath("Library/Trip"), otherName: nil))
    #expect(try !plain.isListed(as: RelativePath("Library/Trip"), otherName: "trip"))
    #expect(try !plain.isListed(as: RelativePath("Library/TRIP"), otherName: nil))
}

@Test func folderTakesANewSpellingButNotAnotherPath() throws {
    var folder = try folder()
    try folder.updateNames(path: try RelativePath("Library/TRIP"), otherName: "trip")
    #expect(folder.path.displayPath == "Library/TRIP" && folder.otherName == "trip")

    let named = folder
    for path in ["Library/Other", "Library/Trip/Deep", "Other/Trip"] {
        var unchanged = named
        #expect(throws: CatalogError.invalidFolder) {
            try unchanged.updateNames(path: RelativePath(path), otherName: nil)
        }
        #expect(unchanged == named)
    }
}

@Test func onlyACompletelyIndexedFolderThatIsNotMissingCanBeRescanned() throws {
    #expect(try folder(.indexed).canBeRescanned)
    #expect(try folder(.stale, lastCheckedAt: 5).canBeRescanned)
    #expect(try !folder(.stale, lastCheckedAt: nil).canBeRescanned)
    #expect(try !folder(.notIndexed, lastCheckedAt: nil).canBeRescanned)
    #expect(try !folder(.stale, lastCheckedAt: 5, isMissing: true).canBeRescanned)
}

@Test func onlyAFolderThatCouldBeChosenAgainIsLeftToChoose() throws {
    #expect(try folder(.notIndexed, lastCheckedAt: nil).isLeftToChoose)
    #expect(try folder(.stale, lastCheckedAt: nil).isLeftToChoose)
    #expect(try !folder(id: 1, in: nil, .notIndexed, lastCheckedAt: nil).isLeftToChoose)
    #expect(try !folder(.notIndexed, lastCheckedAt: nil, isMissing: true).isLeftToChoose)
    #expect(try !folder(.notIndexed, lastCheckedAt: nil, failure: .timedOut).isLeftToChoose)
    #expect(try !folder(.stale, lastCheckedAt: 5).isLeftToChoose)
    #expect(try !folder(.indexing, lastCheckedAt: nil).isLeftToChoose)
}

@Test func onlyFoldersThatMayHaveSubfoldersCanBeExpanded() throws {
    #expect(try folder(.notIndexed, lastCheckedAt: nil).mayHaveMoreSubfolders)
    #expect(try folder(.indexed).mayHaveMoreSubfolders)
    #expect(try !folder(.notIndexed, lastCheckedAt: nil, subfoldersKnown: true).mayHaveMoreSubfolders)
    #expect(try !folder(.stale, lastCheckedAt: 5, subfoldersKnown: true).mayHaveMoreSubfolders)
    #expect(try folder(id: 1, in: nil, .notIndexed, lastCheckedAt: nil, subfoldersKnown: true).mayHaveMoreSubfolders)
    #expect(try !folder(id: 1, in: nil, .indexed, subfoldersKnown: true).mayHaveMoreSubfolders)
    #expect(try !folder(.stale, lastCheckedAt: nil, isMissing: true).mayHaveMoreSubfolders)
}
