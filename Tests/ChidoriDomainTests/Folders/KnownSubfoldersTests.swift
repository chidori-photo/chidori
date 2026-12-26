// Covers features/browsing/folder-tree.feature.
import Testing
import ChidoriDomain

private func folder(_ state: IndexState, isMissing: Bool = false, subfoldersKnown: Bool = false) throws -> Folder {
    try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/Trip"),
        indexState: state,
        lastCheckedAt: state == .indexed ? 5 : nil,
        isMissing: isMissing,
        subfoldersKnown: subfoldersKnown
    )
}

@Test func listingAndIndexingBothFindTheSubfolders() throws {
    var listed = try folder(.notIndexed)
    #expect(!listed.subfoldersKnown)
    try listed.markSubfoldersKnown()
    #expect(listed.subfoldersKnown)
    #expect(listed.indexState == .notIndexed)

    var indexed = try folder(.indexing)
    try indexed.finishIndexing(at: 5)
    #expect(indexed.subfoldersKnown)
}

@Test func missingFolderHasNoKnownSubfolders() throws {
    var folder = try folder(.stale, subfoldersKnown: true)
    try folder.markMissing(hasItems: false)
    #expect(!folder.subfoldersKnown)
    #expect(throws: CatalogError.invalidFolder) { try folder.markSubfoldersKnown() }
    #expect(!folder.subfoldersKnown)
}

@Test func expandingListsWhatRescansDoNotCheck() throws {
    for state in IndexState.allCases {
        #expect(try folder(state).isListedWhenExpanded)
        #expect(try folder(state, subfoldersKnown: true).isListedWhenExpanded == (state != .indexed))
    }
    #expect(try !folder(.notIndexed, isMissing: true).isListedWhenExpanded)
}
