// Covers the scopes of jobs with failed and missing folders in
// features/indexing/index-jobs.feature.
import Testing
@testable import ChidoriDomain

/// Library (1) with the folders A (2), A/Inner (3), A/Inner/Deep (4) and B (5).
private func library(
    states: [Int64: IndexState] = [:],
    failed: Set<Int64> = [],
    missing: Set<Int64> = []
) throws -> [Folder] {
    let tree: [(id: Int64, parentID: Int64?, path: String)] = [
        (1, nil, "Library"),
        (2, 1, "Library/A"),
        (3, 2, "Library/A/Inner"),
        (4, 3, "Library/A/Inner/Deep"),
        (5, 1, "Library/B"),
    ]
    return try tree.map { id, parentID, path in
        try Folder(
            id: id,
            volumeID: 1,
            parentID: parentID,
            path: try RelativePath(path),
            indexState: states[id] ?? .notIndexed,
            lastCheckedAt: states[id] == .indexed ? 5 : nil,
            failure: failed.contains(id) ? .unreadable : nil,
            isMissing: missing.contains(id)
        )
    }
}

@Test func missingFoldersAndEverythingInsideThemAreNeverInScope() throws {
    let folders = try library(missing: [2])
    #expect(try IndexScope.everything.coveredFolderIDs(rootID: 1, folders: folders) == [1, 5])
    #expect(try IndexScope.folders([3, 5]).coveredFolderIDs(rootID: 1, folders: folders) == [5])
    #expect(try IndexScope.everything.plan(rootID: 1, folders: folders).changes.map(\.folderID) == [1, 5])
}

@Test func resumingLeavesOutFailedFoldersAndEverythingInsideThem() throws {
    let folders = try library(states: [1: .indexed, 5: .stale], failed: [2])
    #expect(try IndexScope.everything.folderIDsToResume(rootID: 1, folders: folders) == [5])
    #expect(try IndexScope.folders([2, 3, 5]).folderIDsToResume(rootID: 1, folders: folders) == [5])
}

@Test func resumingIgnoresAFailedFolderAboveTheChosenOne() throws {
    // The user chose Inner although A, which contains it, failed earlier.
    let folders = try library(failed: [2])
    #expect(try IndexScope.folders([3]).folderIDsToResume(rootID: 1, folders: folders) == [3, 4])
}

@Test func onlyQueuedAndInterruptedJobsCanBeAbandoned() {
    #expect(IndexJobStatus.allCases.filter(\.canBeAbandoned) == [.queued, .interrupted])
}

@Test func pathIsInsideAFolderOnlyBelowIt() throws {
    let folder = try RelativePath("Library/A")
    #expect(try RelativePath("library/a/x.jpg").isInside(folder))
    #expect(try RelativePath("Library/A/Inner/x.jpg").isInside(folder))
    #expect(try !RelativePath("Library/A").isInside(folder))
    #expect(try !RelativePath("Library/AB/x.jpg").isInside(folder))
}
