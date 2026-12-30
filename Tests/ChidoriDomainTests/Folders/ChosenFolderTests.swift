// Covers features/indexing/chosen-folders.feature.
import Testing
import ChidoriDomain

private func folder(
    _ id: Int64,
    _ path: String,
    in parentID: Int64?,
    _ state: IndexState = .notIndexed,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil,
    isMissing: Bool = false,
    isChosen: Bool = true
) throws -> Folder {
    try Folder(
        id: id,
        volumeID: 1,
        parentID: parentID,
        path: try RelativePath(path),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure,
        isMissing: isMissing,
        isChosen: isChosen
    )
}

@Test func onlyAFolderThatWasNeverIndexedLosesItsMarkWhenAbandoned() throws {
    var partial = try folder(2, "Library/A", in: 1, .stale, isChosen: false)
    partial.choose()
    #expect(partial.isChosen)
    partial.abandonIndexing()
    #expect(!partial.isChosen)

    var finished = try folder(3, "Library/B", in: 1, .stale, lastCheckedAt: 5)
    finished.abandonIndexing()
    #expect(finished.isChosen)
}

@Test func automaticScopeHoldsChosenFoldersThatWereNeverCompletelyIndexed() throws {
    let folders = [
        try folder(1, "Library", in: nil, isChosen: false),
        try folder(2, "Library/Indexed", in: 1, .indexed, lastCheckedAt: 5),
        try folder(3, "Library/Indexed/New", in: 2),
        try folder(4, "Library/Partial", in: 1, .stale),
        try folder(5, "Library/Outdated", in: 1, .stale, lastCheckedAt: 5),
        try folder(6, "Library/Other", in: 1, isChosen: false),
        try folder(7, "Library/Failed", in: 1, failure: .timedOut),
        try folder(8, "Library/Failed/A", in: 7, .indexed, lastCheckedAt: 5),
        try folder(9, "Library/Failed/A/B", in: 8),
        try folder(10, "Library/Gone", in: 1, isMissing: true),
        try folder(11, "Library/Gone/A", in: 10),
    ]
    #expect(try IndexScope.automatic(rootID: 1, folders: folders) == .folders([3, 4]))
    #expect(try IndexScope.automatic(rootID: 1, folders: Array(folders.prefix(2))) == nil)
}

@Test(arguments: [
    (.queued, true, true),
    (.interrupted, true, true),
    (.running, true, false),
    (.completed, true, false),
    (.queued, false, false),
    (.interrupted, false, false),
] as [(IndexJobStatus, Bool, Bool)])
func onlyAnAutomaticJobThatIsNotRunningCanBeReplaced(
    status: IndexJobStatus,
    isAutomatic: Bool,
    expected: Bool
) throws {
    let job = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: status, isAutomatic: isAutomatic)
    #expect(job.canBeReplaced == expected)
}
