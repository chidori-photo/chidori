// Scenarios: The message says what is indexed and what is left, and What the message names in
// features/indexing/indexing-flow.feature.
import Testing
import ChidoriDomain

private func folder(
    _ id: Int64, _ path: String, in parentID: Int64?, _ state: IndexState,
    failure: FolderFailure? = nil, isMissing: Bool = false, isChosen: Bool = true
) throws -> Folder {
    Folder(
        id: id, volumeID: 1, parentID: parentID, path: try RelativePath(path), indexState: state,
        lastCheckedAt: state == .indexed ? 5 : nil, failure: failure, isMissing: isMissing, isChosen: isChosen)
}

/// Each folder has as many photos as its ID says.
private func indexed(_ scope: IndexScope, _ folders: [Folder], isAutomatic: Bool = false) throws -> IndexedFolders {
    let job = IndexJob(id: 1, rootID: 1, scope: scope, status: .completed, isAutomatic: isAutomatic)
    return try IndexedFolders(of: job, in: folders) { Int($0.reduce(0, +)) }
}

@Test func anIndexedFolderIsNamedWithItsSubfoldersAndWhatIsLeft() throws {
    let folders = [
        try folder(1, "Library", in: nil, .notIndexed),
        try folder(2, "Library/Travel", in: 1, .indexed),
        try folder(3, "Library/Travel/Rome", in: 2, .indexed),
        try folder(4, "Library/Travel/Gone", in: 2, .stale, isMissing: true),
        try folder(5, "Library/Work", in: 1, .indexed),
    ]
    #expect(try indexed(.folders([2]), folders) == IndexedFolders(
        names: ["Travel"], hasSubfolders: true, leavesOthers: true, folderCount: 2, photoAndVideoCount: 5))
    #expect(try indexed(.folders([5]), folders) == IndexedFolders(
        names: ["Work"], leavesOthers: true, folderCount: 1, photoAndVideoCount: 5))
}

@Test func foldersInsideOthersAreNotNamedAndTheRestIsInTheOrderOfTheTree() throws {
    let folders = [
        try folder(1, "Library", in: nil, .notIndexed),
        try folder(2, "Library/Travel", in: 1, .indexed),
        try folder(3, "Library/Travel/Rome", in: 2, .indexed),
        try folder(4, "Library/Family", in: 1, .indexed),
    ]
    let result = try indexed(.folders([2, 3, 4]), folders)
    #expect(result.names == ["Family", "Travel"])
    #expect(result.hasSubfolders)
    #expect(result.photoAndVideoCount == 9)
}

/// Whichever folders the last job was about.
@Test func onceNothingIsLeftItIsTheWholeLibrary() throws {
    let folders = [
        try folder(1, "Library", in: nil, .indexed),
        try folder(2, "Library/Travel", in: 1, .indexed),
        try folder(3, "Library/Gone", in: 1, .notIndexed, isMissing: true),
    ]
    for scope in [IndexScope.everything, try .folders([2])] {
        let result = try indexed(scope, folders)
        #expect(result.isWholeLibrary)
        #expect(!result.leavesOthers)
        #expect(result.folderCount == 2)
        #expect(result.photoAndVideoCount == 3)
    }
}

@Test func whatCouldNotBeReadIsNotCalledIndexed() throws {
    let folders = [
        try folder(1, "Library", in: nil, .indexed),
        try folder(2, "Library/Travel", in: 1, .indexed),
        try folder(3, "Library/Travel/Locked", in: 2, .notIndexed, failure: .permissionDenied),
        try folder(4, "Library/Work", in: 1, .indexed),
    ]
    let travel = try indexed(.folders([2]), folders)
    #expect(travel.hasUnreadable)
    #expect(!travel.isWholeLibrary)
    #expect(travel.folderCount == 1)
    #expect(travel.photoAndVideoCount == 2)
    // Choosing Locked again wouldn't help.
    let work = try indexed(.folders([4]), folders)
    #expect(!work.hasUnreadable)
    #expect(!work.isWholeLibrary)
    #expect(!work.leavesOthers)
    #expect(try indexed(.folders([3]), folders).folderCount == 0)
}

/// A folder that is stale because of a change was indexed, but one that indexing never
/// finished wasn't.
@Test func onlyFoldersThatWereNeverFinishedAreLeft() throws {
    var changed = try folder(3, "Library/Work", in: 1, .indexed)
    try changed.transitionIndexState(to: .stale)
    let root = try folder(1, "Library", in: nil, .indexed)
    let travel = try folder(2, "Library/Travel", in: 1, .indexed)
    let result = try indexed(.folders([2]), [root, travel, changed])
    #expect(!result.leavesOthers)
    #expect(!result.isWholeLibrary)
    #expect(try indexed(.folders([2]), [root, travel, folder(3, "Library/Work", in: 1, .stale)]).leavesOthers)
}

/// The volume had it when the job was queued.
@Test func aFolderThatWentMissingIsStillNamed() throws {
    let result = try indexed(.folders([2]), [
        try folder(1, "Library", in: nil, .notIndexed),
        try folder(2, "Library/Travel", in: 1, .notIndexed, isMissing: true),
    ])
    #expect(result.names == ["Travel"])
    #expect(result.folderCount == 0)
}
