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
    #expect(complete.isComplete)
}

@Test func coverageWithActiveJobIsNotCompleteEvenWhenAllFoldersAreIndexed() throws {
    let job = IndexJob(id: 9, rootID: 1, scope: .everything, status: .interrupted)
    let coverage = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 2,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: job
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
            activeJob: IndexJob(id: 1, rootID: 2, scope: .everything, status: .queued)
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
