// Covers features/indexing/folder-index-states.feature.
import Testing
@testable import ChidoriDomain

private func folder(
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil
) throws -> Folder {
    try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: state,
        lastCheckedAt: lastCheckedAt ?? (state == .indexed ? 5 : nil),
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

    try failed.startIndexing()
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

@Test func scheduledRescanRecordsTheCheckTimeOfIndexedAndStaleFolders() throws {
    var indexed = try folder(.indexed, lastCheckedAt: 1)
    try indexed.recordRescan(at: 2, listedModifiedAt: nil)
    #expect(indexed.indexState == .indexed)
    #expect(indexed.lastCheckedAt == 2)
    #expect(indexed.failure == nil)

    var stale = try folder(.stale, lastCheckedAt: 1, failure: .unreadable)
    try stale.recordRescan(at: 3, listedModifiedAt: nil)
    #expect(stale.indexState == .indexed)
    #expect(stale.lastCheckedAt == 3)
    #expect(stale.failure == nil)

    for state in [IndexState.notIndexed, .indexing] {
        var other = try folder(state)
        #expect(throws: CatalogError.invalidIndexTransition(from: state, to: .indexed)) {
            try other.recordRescan(at: 4, listedModifiedAt: nil)
        }
        #expect(other.indexState == state)
        #expect(other.lastCheckedAt == nil)
    }
}

@Test func folderThatIsNotIndexedOrStaleCannotFailOrStop() throws {
    for state in [IndexState.notIndexed, .stale] {
        var idle = try folder(state)
        #expect(throws: CatalogError.self) {
            try idle.failIndexing(.unreadable, hasItems: false)
        }
        #expect(idle.indexState == state)
        #expect(idle.failure == nil)
    }
}
