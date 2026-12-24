// Covers how much work large folders and selections take
// (features/browsing/large-folders.feature, features/browsing/selection.feature).
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Counts how often it is looked up. Sets and dictionaries hash a key each time.
private struct CountedKey: Hashable {
    final class Counter { var lookups = 0 }

    let id: Int
    let counter: Counter

    static func == (left: Self, right: Self) -> Bool { left.id == right.id }

    func hash(into hasher: inout Hasher) {
        counter.lookups += 1
        hasher.combine(id)
    }
}

@Test(arguments: [(loaded: 1_000, wanted: 3), (loaded: 3, wanted: 1_000)])
func findingLoadedPhotosGoesThroughTheSmallerSet(loaded: Int, wanted: Int) {
    let counter = CountedKey.Counter()
    func keys(_ range: Range<Int>) -> [CountedKey] { range.map { CountedKey(id: $0, counter: counter) } }
    // They have two in common.
    let entries = Dictionary(uniqueKeysWithValues: keys(0..<loaded).map { ($0, $0.id) })
    let wanted = Set(keys(loaded - 2..<loaded - 2 + wanted))
    counter.lookups = 0
    #expect(Set(entries.keys(among: wanted).map(\.id)) == [loaded - 2, loaded - 1])
    // Three to look for, and two that go into the result.
    #expect(counter.lookups <= 10)
}
