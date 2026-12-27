// Scenarios: "Update tells what it would do" in features/collections/open-a-smart-collection.feature
import Testing
import ChidoriDomain

@Test(arguments: [
    ([], [], 0, 0),
    ([1, 2, 3], [3, 1, 2], 0, 0),
    ([1, 2, 3], [], 3, 0),
    ([], [4, 5], 0, 2),
    ([5, 1, 3], [1, 2, 4, 5], 1, 2),
] as [([Int64], [Int64], Int, Int)])
func theChangesAreCountedWhateverTheOrder(shown: [Int64], found: [Int64], leaving: Int, arriving: Int) {
    let changes = CollectionChanges(from: shown, to: found)
    #expect(changes == CollectionChanges(leavingCount: leaving, arrivingCount: arriving))
    #expect(changes.isEmpty == (leaving == 0 && arriving == 0))
}
