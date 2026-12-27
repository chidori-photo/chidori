// Rule: I always see that a filter hides photos, in features/browsing/filter-bar.feature. Without
// `AppModel`.
import Testing
import ChidoriDomain
@testable import ChidoriApp

@MainActor
struct FilterStateTests {
    private let red = MediaFilter(labels: [.red])
    private let rome = MediaFilter(keywordIDs: [1])
    private let none = MediaFilter()

    private func filtering(_ chosen: MediaFilter, showsBar: Bool = false) -> FilterState {
        let state = FilterState()
        state.chosen = chosen
        state.showsBar = showsBar
        return state
    }

    @Test func withoutTheBarTheRowIsThereWhileSomethingIsFiltered() {
        #expect(!filtering(none).showsRow(over: none, inCollection: false))
        #expect(filtering(red).showsRow(over: red, inCollection: false))
        #expect(filtering(red).showsRow(over: none, inCollection: false), "still looking for the photos")
        #expect(filtering(none).showsRow(over: red, inCollection: false), "not all photos are back yet")
        #expect(!filtering(red).showsRow(over: nil, inCollection: false), "no photos in view")
    }

    @Test func theBarIsThereExceptInASmartCollection() {
        for shown in [nil, none, red] {
            #expect(filtering(none, showsBar: true).showsRow(over: shown, inCollection: false))
            #expect(!filtering(red, showsBar: true).showsRow(over: shown, inCollection: true))
        }
    }

    /// Otherwise the line would say nothing after Clear Filter, while photos are still hidden.
    @Test func theNameIsThatOfTheChosenFilterOrElseOfTheOneInView() {
        #expect(filtering(red).named(over: none) == red)
        #expect(filtering(rome).named(over: red) == rome)
        #expect(filtering(none).named(over: red) == red)
        #expect(filtering(none).named(over: none) == none)
    }
}
