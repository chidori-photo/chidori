// Covers features/indexing/folder-index-states.feature.
import Testing
@testable import ChidoriDomain

private func folder(
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil
) throws -> Folder {
    Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure
    )
}

@Test(arguments: [
    (lastCheckedAt: nil, hasItems: false, expected: .notIndexed),
    (lastCheckedAt: nil, hasItems: true, expected: .stale),
    (lastCheckedAt: 5, hasItems: false, expected: .stale),
    (lastCheckedAt: 5, hasItems: true, expected: .stale),
] as [(lastCheckedAt: Int64?, hasItems: Bool, expected: IndexState)])
func stoppedFolderLooksIndexedOnlyIfItWas(
    lastCheckedAt: Int64?,
    hasItems: Bool,
    expected: IndexState
) throws {
    var stopped = try folder(.indexing, lastCheckedAt: lastCheckedAt)
    try stopped.stopIndexing(hasItems: hasItems)
    #expect(stopped.indexState == expected)
    #expect(stopped.lastCheckedAt == lastCheckedAt)
    #expect(stopped.failure == nil)
}

@Test func failedFolderKeepsTheReasonUntilItIsTriedAgain() throws {
    var failed = try folder(.indexing)
    try failed.failIndexing(.permissionDenied, hasItems: false)
    #expect(failed.indexState == .notIndexed)
    #expect(failed.failure == .permissionDenied)

    try failed.transitionIndexState(to: .indexing)
    #expect(failed.failure == nil)
    try failed.finishIndexing(at: 1_234)
    #expect(failed.indexState == .indexed)
    #expect(failed.lastCheckedAt == 1_234)
}

@Test func rescanThatSucceedsClearsTheFailureOfAStaleFolder() throws {
    var stale = try folder(.stale, lastCheckedAt: 1, failure: .unreadable)
    try stale.finishIndexing(at: 2)
    #expect(stale.indexState == .indexed)
    #expect(stale.failure == nil)
    #expect(stale.lastCheckedAt == 2)
}

@Test func onlyAFolderBeingIndexedCanFailOrStop() throws {
    for state in [IndexState.notIndexed, .indexed, .stale] {
        var idle = try folder(state)
        #expect(throws: CatalogError.self) {
            try idle.failIndexing(.unreadable, hasItems: false)
        }
        #expect(idle.indexState == state)
        #expect(idle.failure == nil)
    }
}
