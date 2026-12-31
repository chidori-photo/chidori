// Covers what is left to index in features/indexing/indexing-flow.feature.
import Testing
@testable import ChidoriDomain

private func root(
    _ state: IndexState,
    lastCheckedAt: Int64? = nil,
    failure: FolderFailure? = nil,
    subfoldersKnown: Bool = true
) throws -> Folder {
    try Folder(
        id: 1,
        volumeID: 1,
        parentID: nil,
        path: try RelativePath("Library"),
        indexState: state,
        lastCheckedAt: lastCheckedAt,
        failure: failure,
        subfoldersKnown: subfoldersKnown
    )
}

@Test func foldersLeftToChooseComeBeforeEverythingElse() throws {
    #expect(LeftToIndex(root: try root(.indexed, lastCheckedAt: 5), hasFoldersToChoose: true, unindexedCount: 0)
        == .folders)
    #expect(LeftToIndex(root: try root(.notIndexed, subfoldersKnown: false), hasFoldersToChoose: false, unindexedCount: 2)
        == .folders)
    #expect(LeftToIndex(root: try root(.notIndexed, subfoldersKnown: true), hasFoldersToChoose: false, unindexedCount: 0)
        == .nothing)
    #expect(LeftToIndex(root: try root(.indexed, lastCheckedAt: 5, subfoldersKnown: false),
        hasFoldersToChoose: false, unindexedCount: 0) == .nothing)
}

@Test func onlyTheRootFolderNeverFinishedAloneIsLeftDirectlyInIt() throws {
    #expect(LeftToIndex(root: try root(.notIndexed), hasFoldersToChoose: false, unindexedCount: 1)
        == .onlyDirectlyInRoot(name: "Library"))

    // More than one, already checked, or failed: only problems are left.
    #expect(LeftToIndex(root: try root(.notIndexed), hasFoldersToChoose: false, unindexedCount: 2)
        == .onlyProblems)
    #expect(LeftToIndex(root: try root(.stale, lastCheckedAt: 5), hasFoldersToChoose: false, unindexedCount: 1)
        == .onlyProblems)
    #expect(LeftToIndex(root: try root(.notIndexed, failure: .unreadable), hasFoldersToChoose: false, unindexedCount: 1)
        == .onlyProblems)
}
