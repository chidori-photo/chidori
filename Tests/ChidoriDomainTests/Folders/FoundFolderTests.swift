// Covers which folders an index job indexes when it finds them, in
// features/indexing/index-jobs.feature and features/indexing/missing-files-and-folders.feature.
import Testing
import ChidoriDomain

private func folder(
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil,
    isMissing: Bool = false
) throws -> Folder {
    try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/Trip"),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure,
        isMissing: isMissing
    )
}

@Test func onlyAnIndexJobIndexesTheNewFoldersItFinds() {
    #expect(FolderFinder.indexJob.stateOfNewFolder == .indexing)
    #expect(FolderFinder.other.stateOfNewFolder == .notIndexed)
}

@Test(arguments: [
    // It came back.
    (.notIndexed, nil, true, .indexing),
    (.stale, nil, true, .indexing),
    (.stale, 5, true, .indexing),
    // It was only listed.
    (.notIndexed, nil, false, .indexing),
    // The job knows it already, or rescans check it.
    (.indexing, nil, false, .indexing),
    (.stale, 5, false, .stale),
    (.indexed, 5, false, .indexed),
] as [(IndexState, Int64?, Bool, IndexState)])
func indexJobIndexesAFolderThatCameBackOrWasOnlyListed(
    state: IndexState,
    lastCheckedAt: Int64?,
    isMissing: Bool,
    expected: IndexState
) throws {
    let known = try folder(state, lastCheckedAt: lastCheckedAt, isMissing: isMissing)

    var foundByJob = known
    try foundByJob.markFound(by: .indexJob)
    #expect(foundByJob == (try folder(expected, lastCheckedAt: lastCheckedAt)))

    var foundByOther = known
    try foundByOther.markFound(by: .other)
    #expect(foundByOther == (try folder(state, lastCheckedAt: lastCheckedAt)))
}

/// Otherwise the same bad folder would stop the job every time.
@Test(arguments: [false, true])
func indexJobLeavesAFolderThatFailedAlone(isMissing: Bool) throws {
    var failed = try folder(.notIndexed, failure: .timedOut, isMissing: isMissing)
    try failed.markFound(by: .indexJob)
    #expect(failed == (try folder(.notIndexed, failure: .timedOut)))
}

@Test func missingFolderCannotBeIndexedBeforeItIsFound() throws {
    let missing = try folder(.stale, lastCheckedAt: 5, failure: .timedOut, isMissing: true)
    var folder = missing
    #expect(throws: CatalogError.folderMissing(2)) { try folder.startIndexing() }
    #expect(throws: CatalogError.folderMissing(2)) { try folder.finishIndexing(at: 6) }
    #expect(throws: CatalogError.folderMissing(2)) { try folder.recordRescan(at: 6, listedModifiedAt: nil) }
    #expect(folder == missing)
}
