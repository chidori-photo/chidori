// Covers features/indexing/index-jobs.feature.
import Testing
@testable import ChidoriDomain

@Test func jobStatusesUseStableNames() {
    #expect(IndexJobStatus.allCases == [.queued, .running, .interrupted, .completed])
    #expect(IndexJobStatus.allCases.map(\.rawValue) == ["queued", "running", "interrupted", "completed"])
}

@Test func legalJobTransitions() {
    #expect(IndexJobStatus.queued.canTransition(to: .running))
    #expect(IndexJobStatus.running.canTransition(to: .interrupted))
    #expect(IndexJobStatus.running.canTransition(to: .completed))
    #expect(IndexJobStatus.interrupted.canTransition(to: .running))
}

@Test func illegalJobTransitionsAreRefused() {
    #expect(!IndexJobStatus.queued.canTransition(to: .queued))
    #expect(!IndexJobStatus.queued.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.queued.canTransition(to: .completed))
    #expect(!IndexJobStatus.running.canTransition(to: .queued))
    #expect(!IndexJobStatus.running.canTransition(to: .running))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .queued))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.interrupted.canTransition(to: .completed))
    #expect(!IndexJobStatus.completed.canTransition(to: .queued))
    #expect(!IndexJobStatus.completed.canTransition(to: .running))
    #expect(!IndexJobStatus.completed.canTransition(to: .interrupted))
    #expect(!IndexJobStatus.completed.canTransition(to: .completed))
}

/// Library (1) with the folders A (2) and A/Inner (3).
private func library(
    _ root: IndexState = .indexed,
    a: IndexState = .indexed,
    inner: IndexState = .indexed,
    chosen: Set<Int64> = [1, 2, 3],
    failed: Set<Int64> = []
) throws -> [Folder] {
    let tree: [(id: Int64, parentID: Int64?, path: String, state: IndexState)] = [
        (1, nil, "Library", root),
        (2, 1, "Library/A", a),
        (3, 2, "Library/A/Inner", inner),
    ]
    return try tree.map { id, parentID, path, state in
        try Folder(
            id: id,
            volumeID: 1,
            parentID: parentID,
            path: try RelativePath(path),
            indexState: state,
            lastCheckedAt: state == .indexed ? 5 : nil,
            failure: failed.contains(id) ? .unreadable : nil,
            isChosen: chosen.contains(id)
        )
    }
}

@Test func jobChangesItsStatusOnlyInALegalOrder() throws {
    let folders = try library()
    var job = try IndexJob(id: 1, rootID: 1, scope: .everything, status: .queued)
    #expect(throws: CatalogError.invalidIndexJobTransition(from: .queued, to: .completed)) {
        try job.complete(in: folders)
    }
    #expect(throws: CatalogError.invalidIndexJobTransition(from: .queued, to: .interrupted)) {
        try job.interrupt()
    }
    #expect(job.status == .queued)

    try job.start()
    #expect(job.status == .running)
    try job.interrupt()
    #expect(job.status == .interrupted)
    try job.start()
    #expect(job.status == .running)
    try job.complete(in: folders)
    #expect(job.status == .completed)
}

@Test func jobIsNotCompleteWhileOneOfItsFoldersIsStillBeingIndexed() throws {
    let running = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .running)

    var job = running
    #expect(throws: CatalogError.indexScopeIncomplete) {
        try job.complete(in: library(inner: .indexing))
    }
    #expect(job == running)
    // The root folder isn't in the scope, and a folder that failed doesn't hold the job up.
    try job.complete(in: library(.indexing, inner: .notIndexed, failed: [3]))
    #expect(job.status == .completed)
}

@Test func automaticJobDoesNotWaitForFoldersThatAreNotChosen() throws {
    var job = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .running, isAutomatic: true)
    #expect(throws: CatalogError.indexScopeIncomplete) {
        try job.complete(in: library(inner: .indexing))
    }
    try job.complete(in: library(inner: .indexing, chosen: [2]))
    #expect(job.status == .completed)
}

@Test func automaticJobCannotCoverTheWholeRoot() throws {
    #expect(throws: CatalogError.invalidIndexScope) {
        _ = try IndexJob(id: 1, rootID: 1, scope: .everything, status: .queued, isAutomatic: true)
    }
    #expect(try !IndexJob(id: 1, rootID: 1, scope: .everything, status: .queued).isAutomatic)
    let folders = try IndexScope.folders([2])
    let automatic = try IndexJob(
        id: 1, rootID: 1, scope: folders, status: .queued, isAutomatic: true
    )
    #expect(automatic.isAutomatic && automatic.scope == folders)
}

@Test func jobTransitionMutationHelperMatchesCanTransition() {
    var status = IndexJobStatus.queued
    #expect(status.transition(to: .completed) == false)
    #expect(status == .queued)
    #expect(status.transition(to: .running) == true)
    #expect(status == .running)
}

private func folder(
    _ id: Int64,
    in parentID: Int64?,
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    isChosen: Bool = true,
    path: String? = nil
) throws -> Folder {
    try Folder(
        id: id,
        volumeID: 1,
        parentID: parentID,
        path: try RelativePath(path ?? (id == 1 ? "Library" : "Library/Folder \(id)")),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        isChosen: isChosen
    )
}

@Test func anAutomaticJobResumesOnlyChosenFoldersThatWereNeverFinished() throws {
    let folders = [
        try folder(1, in: nil, .indexed, lastCheckedAt: 5),
        try folder(2, in: 1, .stale, lastCheckedAt: 5),
        try folder(3, in: 1, .notIndexed, lastCheckedAt: nil),
        try folder(4, in: 1, .notIndexed, lastCheckedAt: nil, isChosen: false),
    ]
    let scope = try IndexScope.folders([1])
    let manual = try IndexJob(id: 1, rootID: 1, scope: scope, status: .running)
    #expect(try manual.folderIDsToResume(in: folders) == [2, 3, 4])
    let automatic = try IndexJob(id: 2, rootID: 1, scope: scope, status: .running, isAutomatic: true)
    #expect(try automatic.folderIDsToResume(in: folders) == [3])
}

@Test func stoppingAJobStopsOnlyTheFoldersItStillIndexed() throws {
    let folders = [
        try folder(1, in: nil, .indexed, lastCheckedAt: 5),
        try folder(2, in: 1, .indexing),
        try folder(3, in: 1, .indexing),
        try folder(4, in: 2, .stale, lastCheckedAt: 5, path: "Library/Folder 2/Folder 4"),
    ]
    let job = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .running)
    let changed = try job.changesToStop(in: folders).applied(to: folders, withItems: [2])
    #expect(changed.map(\.id) == [2])
    #expect(changed.first?.indexState == .stale)
}

@Test func abandoningStopsIndexingAndUnchoosesUnfinishedFoldersInScope() throws {
    let folders = [
        try folder(1, in: nil, .stale, lastCheckedAt: nil),
        try folder(2, in: 1, .stale, lastCheckedAt: nil),
        try folder(3, in: 1, .stale, lastCheckedAt: 5),
        try folder(4, in: 2, .stale, lastCheckedAt: nil),
    ]
    let job = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .running)
    let changed = try job.changesToStop(in: folders, isAbandoned: true).applied(to: folders)
    #expect(changed.map(\.id) == [2, 4])
    #expect(changed.allSatisfy { !$0.isChosen })
}

@Test func stoppingAJobWithoutAbandoningLeavesItsFoldersChosen() throws {
    let folders = [
        try folder(1, in: nil, .indexed, lastCheckedAt: 5),
        try folder(2, in: 1, .stale, lastCheckedAt: nil),
    ]
    let job = try IndexJob(id: 1, rootID: 1, scope: .folders([2]), status: .running)
    #expect(try job.changesToStop(in: folders).applied(to: folders).isEmpty)
}
