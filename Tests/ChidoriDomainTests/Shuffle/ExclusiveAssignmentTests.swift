// Covers features/browsing/shuffle.feature: "A photo with several matching
// groups is shown once".
import Testing
import ChidoriDomain

private let fourGroups = [3, 8, 11, 40].map(ShuffleGroupKey.folder)

@Test func theChosenGroupDoesNotDependOnTheListOfGroups() {
    let seed = ShuffleSeed(rawValue: 5)
    for item in Int64(1)...200 {
        let group = ExclusiveAssignment.group(of: item, among: fourGroups, seed: seed)
        #expect(fourGroups.contains(group))
        #expect(ExclusiveAssignment.group(of: item, among: fourGroups.reversed(), seed: seed) == group)
        let repeated = fourGroups + [fourGroups[0], fourGroups[0]]
        #expect(ExclusiveAssignment.group(of: item, among: repeated, seed: seed) == group)
    }
}

@Test func everyGroupIsChosenEquallyOften() {
    // Over many items with one seed, and over many seeds for one item.
    let overItems = (Int64(1)...8_000).map {
        ExclusiveAssignment.group(of: $0, among: fourGroups, seed: ShuffleSeed(rawValue: 5))
    }
    let overSeeds = (UInt64(1)...8_000).map {
        ExclusiveAssignment.group(of: 1, among: fourGroups, seed: ShuffleSeed(rawValue: $0))
    }
    for choices in [overItems, overSeeds] {
        for group in fourGroups {
            // 2,000 expected, with a standard deviation of 39.
            #expect(abs(choices.count { $0 == group } - 2_000) < 200)
        }
    }
}

@Test func anItemWithoutGroupsCountsAsWithoutValue() {
    let group = ExclusiveAssignment.group(of: 1, among: [], seed: ShuffleSeed(rawValue: 5))
    #expect(group == .withoutValue)
}
