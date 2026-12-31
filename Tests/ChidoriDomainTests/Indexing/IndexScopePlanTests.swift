// Covers what queuing a job changes in features/catalog/index-scope.feature and
// features/indexing/chosen-folders.feature.
import Testing
import ChidoriDomain

private func folder(
    _ id: Int64,
    _ path: String,
    in parentID: Int64?,
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil,
    isMissing: Bool = false,
    isChosen: Bool = false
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

@Test func queuingAJobStartsAndChoosesTheFoldersOfItsScope() throws {
    let folders = [
        try folder(1, "Library", in: nil, .notIndexed),
        try folder(2, "Library/A", in: 1, .stale, lastCheckedAt: 5),
        try folder(3, "Library/A/Failed", in: 2, .notIndexed, failure: .timedOut, isChosen: true),
        try folder(4, "Library/A/Gone", in: 2, .stale, lastCheckedAt: 5, isMissing: true),
        try folder(5, "Library/A/Gone too", in: 2, .stale, lastCheckedAt: 5, isMissing: true, isChosen: true),
        try folder(6, "Library/A/Indexed", in: 2, .indexed, lastCheckedAt: 5),
        try folder(7, "Library/A/Done", in: 2, .indexed, lastCheckedAt: 5, isChosen: true),
        try folder(8, "Library/Other", in: 1, .notIndexed),
    ]
    let scope = try IndexScope.folders([2])
    let plan = try scope.planRemaining(rootID: 1, folders: folders)

    // Folders that stay as they are aren't returned, so nothing writes them.
    let changes = try plan.changesToQueue(for: scope, rootID: 1, folders: folders)
    #expect(try changes.applied(to: folders) == [
        try folder(2, "Library/A", in: 1, .indexing, lastCheckedAt: 5, isChosen: true),
        try folder(3, "Library/A/Failed", in: 2, .indexing, isChosen: true),
        try folder(4, "Library/A/Gone", in: 2, .stale, lastCheckedAt: 5, isMissing: true, isChosen: true),
        try folder(6, "Library/A/Indexed", in: 2, .indexed, lastCheckedAt: 5, isChosen: true),
    ])
}

@Test func planThatNoLongerFitsTheFoldersChangesNothing() throws {
    let planned = [
        try folder(1, "Library", in: nil, .notIndexed),
        try folder(2, "Library/A", in: 1, .notIndexed),
    ]
    let plan = try IndexScope.everything.plan(rootID: 1, folders: planned)
    let now = [planned[0], try folder(2, "Library/A", in: 1, .indexed, lastCheckedAt: 5)]
    #expect(throws: CatalogError.indexStateConflict(folderID: 2, expected: .notIndexed, actual: .indexed)) {
        _ = try plan.changesToQueue(for: .everything, rootID: 1, folders: now)
    }
}
