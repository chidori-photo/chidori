// Covers features/labeling/undo.feature.
import Testing
import ChidoriDomain

@Test func onlyChangesBeforeAMatchAskWhatItBrought() {
    var matches = MatchHistory()
    matches.add(toItem: 1, label: nil, rating: .unrated, keywordIDs: [])
    #expect(matches.count == 0)
    matches.add(toItem: 1, label: .red, rating: .unrated, keywordIDs: [5])
    matches.add(toItem: 2, label: nil, rating: .unrated, keywordIDs: [6])
    #expect(matches.count == 2)
    #expect(matches.broughtLabel(toItem: 1, after: 0))
    #expect(!matches.broughtLabel(toItem: 1, after: 1))
    #expect(!matches.broughtLabel(toItem: 2, after: 0))
    #expect(matches.broughtKeyword(5, toItem: 1, after: 0))
    #expect(!matches.broughtKeyword(5, toItem: 1, after: 1))
    #expect(!matches.broughtKeyword(6, toItem: 1, after: 0))
    #expect(matches.broughtKeyword(6, toItem: 2, after: 1))
}
