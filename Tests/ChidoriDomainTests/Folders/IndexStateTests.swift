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

@Test func transitionMutatesOnlyWhenLegal() {
    var state = IndexState.notIndexed
    let started = state.transition(to: .indexing)
    #expect(started)
    #expect(state == .indexing)
    let repeated = state.transition(to: .indexing)
    #expect(!repeated)
    #expect(state == .indexing)
}
