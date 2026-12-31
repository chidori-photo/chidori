// Covers features/indexing/folder-index-states.feature.
import Testing
@testable import ChidoriDomain

@Test func indexStatesUseStableNames() {
    #expect(IndexState.allCases == [.notIndexed, .indexing, .indexed, .stale])
    #expect(IndexState.allCases.map(\.rawValue) == ["notIndexed", "indexing", "indexed", "stale"])
}

@Test func legalIndexTransitions() {
    #expect(IndexState.notIndexed.canTransition(to: .indexing))
    #expect(IndexState.indexing.canTransition(to: .indexed))
    #expect(IndexState.indexing.canTransition(to: .stale))
    #expect(IndexState.indexing.canTransition(to: .notIndexed))
    #expect(IndexState.indexed.canTransition(to: .indexing))
    #expect(IndexState.indexed.canTransition(to: .stale))
    #expect(IndexState.stale.canTransition(to: .indexing))
    #expect(IndexState.stale.canTransition(to: .indexed))
}

@Test func illegalIndexTransitionsAreRefused() {
    #expect(!IndexState.notIndexed.canTransition(to: .indexed))
    #expect(!IndexState.notIndexed.canTransition(to: .stale))
    #expect(!IndexState.notIndexed.canTransition(to: .notIndexed))
    #expect(!IndexState.indexing.canTransition(to: .indexing))
    #expect(!IndexState.indexed.canTransition(to: .notIndexed))
    #expect(!IndexState.indexed.canTransition(to: .indexed))
    #expect(!IndexState.stale.canTransition(to: .notIndexed))
    #expect(!IndexState.stale.canTransition(to: .stale))
}

@Test func folderChangesItsStateOnlyThroughLegalTransitions() throws {
    var folder = try Folder(
        id: 1,
        volumeID: 1,
        parentID: nil,
        path: try RelativePath("Library"),
        indexState: .notIndexed
    )
    try folder.startIndexing()
    #expect(folder.indexState == .indexing)
    #expect(throws: CatalogError.invalidIndexTransition(from: .indexing, to: .indexing)) {
        try folder.startIndexing()
    }
    #expect(folder.indexState == .indexing)
}
