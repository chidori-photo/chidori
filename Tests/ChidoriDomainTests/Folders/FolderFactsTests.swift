// Covers which facts about a folder fit together, in features/catalog/catalog-schema.feature.
import Testing
import ChidoriDomain

private func folder(
    id: Int64 = 2,
    in parentID: Int64? = 1,
    _ state: IndexState = .notIndexed,
    lastCheckedAt: Int64? = 5,
    failure: FolderFailure? = nil,
    isMissing: Bool = false,
    otherName: String? = nil
) throws -> Folder {
    try Folder(
        id: id,
        volumeID: 1,
        parentID: parentID,
        path: try RelativePath("Library/Trip"),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure,
        isMissing: isMissing,
        otherName: otherName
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

@Test func rootFolderIsNeverMissing() {
    #expect(throws: CatalogError.invalidFolder) { try folder(id: 1, in: nil, isMissing: true) }
}

@Test func secondNameIsNeverEmpty() throws {
    #expect(throws: CatalogError.invalidFolder) { try folder(otherName: "") }

    let known = try folder(otherName: "trip")
    var folder = known
    #expect(throws: CatalogError.invalidFolder) {
        try folder.updateNames(path: known.path, otherName: "")
    }
    #expect(folder == known)
}
