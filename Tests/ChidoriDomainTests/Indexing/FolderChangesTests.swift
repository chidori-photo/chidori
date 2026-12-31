// Covers how index jobs change many folders, in features/indexing/index-jobs.feature.
import Testing
import ChidoriDomain

extension FolderChanges {
    /// The folders that this changes, as they are afterwards.
    func applied(to folders: [Folder], withItems folderIDs: Set<Int64> = []) throws -> [Folder] {
        let ids = Set(try self.folderIDs(changedIn: folders))
        return try folders.filter { ids.contains($0.id) }.map { folder in
            var changed = folder
            try apply(to: &changed) { folderIDs.contains(folder.id) }
            return changed
        }
    }
}

private func folder(
    _ id: Int64, in parentID: Int64? = 1, _ state: IndexState, lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil, isMissing: Bool = false, isChosen: Bool = true
) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: id == 1 ? nil : parentID,
        path: RelativePath(id == 1 ? "Library" : "Library/\(id)"), indexState: state,
        lastCheckedAt: lastCheckedAt, failure: failure, isMissing: isMissing, isChosen: isChosen)
}

@Test func aFolderThatChangedSinceTheJobWasReadIsLeftAsItIs() throws {
    let start = FolderChanges(started: [2], chosen: [2])
    var gone = try folder(2, .stale, lastCheckedAt: 5, isMissing: true, isChosen: false)
    try start.apply(to: &gone) { true }
    #expect(gone == (try folder(2, .stale, lastCheckedAt: 5, isMissing: true)))
    var started = try folder(2, .indexing)
    try start.apply(to: &started) { true }
    #expect(started == (try folder(2, .indexing)))

    var finished = try folder(2, .indexed, lastCheckedAt: 5)
    try FolderChanges(stopped: [2]).apply(to: &finished) { true }
    #expect(finished == (try folder(2, .indexed, lastCheckedAt: 5)))
}

@Test func aNewJobFirstTakesWhatStartingItWouldLeaveOut() throws {
    let folders = [
        try folder(1, .indexed, lastCheckedAt: 5),
        try folder(2, .indexed, lastCheckedAt: 5, isChosen: false),
        try folder(3, .notIndexed, failure: .timedOut),
        try folder(4, .stale, failure: .unreadable),
        try folder(5, .notIndexed),
        try folder(6, .indexing),
        try folder(7, .indexed, lastCheckedAt: 5),
    ]
    let first = FolderChanges(started: [2, 3, 4, 5], chosen: [2, 3, 4, 5]).beforeQueuing(folders)
    #expect(try first.applied(to: folders, withItems: [4]) == [
        // Not chosen yet: until there is a job, nobody may take it for one to index.
        try folder(2, .stale, lastCheckedAt: 5, isChosen: false),
        try folder(3, .notIndexed),
        try folder(4, .stale),
    ])
}

@Test func startingTheUsersJobChoosesAllItsFolders() throws {
    let folders = [
        try folder(1, .indexed, lastCheckedAt: 5, isChosen: false),
        try folder(2, .notIndexed, isChosen: false),
        try folder(3, in: 2, .notIndexed, isMissing: true, isChosen: false),
        try folder(4, .notIndexed, isChosen: false),
    ]
    let own = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .interrupted)
    #expect(try own.changesToStart(in: folders).applied(to: folders) == [
        try folder(2, .indexing),
        try folder(3, in: 2, .notIndexed, isMissing: true),
    ])
    // Folders that the user gave up on aren't chosen, and an automatic job leaves them out.
    let automatic = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .interrupted, isAutomatic: true)
    #expect(try automatic.changesToStart(in: folders).applied(to: folders).isEmpty)
}

@Test func anAutomaticScopeNamesNoFolderInsideAnother() throws {
    let folders = [
        try folder(1, .indexed, lastCheckedAt: 5),
        try folder(2, .notIndexed),
        try folder(3, in: 2, .notIndexed),
        try folder(4, in: 3, .indexed, lastCheckedAt: 5),
        try folder(5, in: 4, .notIndexed),
        try folder(6, .indexed, lastCheckedAt: 5),
        try folder(7, in: 6, .notIndexed),
    ]
    let scope = try #require(try IndexScope.automatic(rootID: 1, folders: folders))
    #expect(scope == (try .folders([2, 7])))
    #expect(try scope.folderIDsToResume(rootID: 1, folders: folders) == [2, 3, 5, 7])
}
