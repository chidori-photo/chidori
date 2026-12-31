// Covers features/indexing/index-coverage.feature.
import Testing
@testable import ChidoriDomain

@Test func coverageComputesTotalsRemainingAndCompleteness() throws {
    let coverage = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 4,
        indexingFolderCount: 2,
        staleFolderCount: 1,
        notIndexedFolderCount: 3,
        activeJob: nil
    )
    #expect(coverage.totalFolderCount == 10)
    #expect(coverage.remainingFolderCount == 6)
    #expect(coverage.isPartial)
    #expect(!coverage.isComplete)
    #expect(!coverage.hasActiveJob)

    let complete = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 5,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: nil
    )
    #expect(complete.totalFolderCount == 5)
    #expect(complete.remainingFolderCount == 0)
    #expect(!complete.isPartial)
}

@Test func coverageIsCompleteWhenEveryChosenFolderIsIndexed() throws {
    func coverage(_ chosen: [IndexState: Int], job: IndexJob? = nil) throws -> IndexCoverage {
        try IndexCoverage(
            rootID: 1,
            indexedFolderCount: 4,
            indexingFolderCount: 0,
            staleFolderCount: 1,
            notIndexedFolderCount: 900,
            activeJob: job,
            chosenFolderCounts: chosen
        )
    }
    let complete = try coverage([.indexed: 4])
    #expect(complete.isComplete)
    // The rest of the library still isn't covered by results.
    #expect(complete.isPartial)

    let unfinished = try coverage([.indexed: 4, .stale: 1, .notIndexed: 2, .indexing: 3])
    #expect(!unfinished.isComplete)
    #expect(unfinished.chosenFolderCount == 10)
    #expect(unfinished.chosenIndexedFolderCount == 4)
    #expect(unfinished.onlyStaleFolderCount == 1)

    #expect(try !coverage([:]).isComplete)
    let job = try IndexJob(id: 9, rootID: 1, scope: .everything, status: .interrupted)
    #expect(try !coverage([.indexed: 4], job: job).isComplete)
}

@Test func failedFoldersAreNotCountedAsStaleToo() throws {
    let failed = try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: .stale,
        failure: .timedOut,
        isChosen: true
    )
    let unchosen = try Folder(
        id: 4,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/C"),
        indexState: .stale,
        failure: .timedOut
    )
    let notStale = try Folder(
        id: 3,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/B"),
        indexState: .notIndexed,
        failure: .timedOut
    )
    let coverage = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 0,
        indexingFolderCount: 0,
        staleFolderCount: 3,
        notIndexedFolderCount: 0,
        activeJob: nil,
        failedFolders: [failed, unchosen, notStale],
        chosenFolderCounts: [.stale: 2]
    )
    #expect(coverage.onlyStaleFolderCount == 1)
    #expect(coverage.staleFolderCount == 3)
}

@Test func coverageFromAFolderCountsUsesTheUnindexedFoldersForWhatIsLeft() throws {
    let unfinished = try Folder(
        id: 1,
        volumeID: 1,
        parentID: nil,
        path: try RelativePath("Library"),
        indexState: .notIndexed,
        subfoldersKnown: true
    )
    let one = try IndexCoverage(
        root: unfinished,
        folderCounts: [.indexed: 5, .notIndexed: 1],
        activeJob: nil,
        failedFolders: [],
        nameConflicts: [],
        hasMissingFolders: false,
        chosenFolderCounts: [:],
        hasFoldersToChoose: false
    )
    #expect(one.left == .onlyDirectlyInRoot(name: "Library"))
    #expect(one.indexedFolderCount == 5)

    let looked = try Folder(
        id: 1,
        volumeID: 1,
        parentID: nil,
        path: try RelativePath("Library"),
        indexState: .indexed,
        lastCheckedAt: 5
    )
    let none = try IndexCoverage(
        root: looked,
        folderCounts: [.indexed: 2],
        activeJob: nil,
        failedFolders: [],
        nameConflicts: [],
        hasMissingFolders: false,
        chosenFolderCounts: [:],
        hasFoldersToChoose: false
    )
    #expect(none.left == .nothing)
}

@Test func changesCanBeCheckedWithAnIndexedFolderOrAMissingOne() throws {
    func coverage(indexed: Int, missing: Bool) throws -> IndexCoverage {
        try IndexCoverage(
            rootID: 1,
            indexedFolderCount: indexed,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: nil,
            hasMissingFolders: missing
        )
    }
    #expect(try coverage(indexed: 1, missing: false).canCheckForChanges)
    #expect(try coverage(indexed: 0, missing: true).canCheckForChanges)
    #expect(try coverage(indexed: 1, missing: true).canCheckForChanges)
    #expect(try !coverage(indexed: 0, missing: false).canCheckForChanges)
}

@Test(arguments: [
    [IndexState.indexed: -1],
    [.indexed: Int.max, .stale: 1],
])
func coverageRejectsInvalidChosenCounts(chosen: [IndexState: Int]) {
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: 1,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: nil,
            chosenFolderCounts: chosen
        )
    }
}

@Test func coverageWithActiveJobIsNotCompleteEvenWhenAllFoldersAreIndexed() throws {
    let job = try IndexJob(id: 9, rootID: 1, scope: .everything, status: .interrupted)
    let coverage = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 2,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: job,
        chosenFolderCounts: [.indexed: 2]
    )
    #expect(coverage.remainingFolderCount == 0)
    #expect(!coverage.isPartial)
    #expect(!coverage.isComplete)
    #expect(coverage.hasActiveJob)
    #expect(coverage.activeJob == job)
}

@Test func coverageRejectsInvalidCountsOrMismatchedJobRoot() {
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 0,
            indexedFolderCount: 0,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: nil
        )
    }
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: -1,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: nil
        )
    }
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: 0,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: try IndexJob(id: 1, rootID: 2, scope: .everything, status: .queued)
        )
    }
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: Int.max,
            indexingFolderCount: 1,
            staleFolderCount: 0,
            notIndexedFolderCount: 0,
            activeJob: nil
        )
    }
    #expect(throws: CatalogError.invalidIndexCoverage) {
        _ = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: 0,
            indexingFolderCount: 0,
            staleFolderCount: Int.max,
            notIndexedFolderCount: 1,
            activeJob: nil
        )
    }
}
