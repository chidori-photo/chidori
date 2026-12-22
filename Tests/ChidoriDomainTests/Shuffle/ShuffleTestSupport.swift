import Testing
@testable import ChidoriDomain

/// The groups of a schedule in order, for tests that don't care about IDs.
func stratifiedSchedule(sizes: [Int], seed: UInt64) throws -> [Int] {
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck {}
    var rounds = BranchRounds(groupSizes: sizes)
    return try rounds.schedule(random: &random, cancellation: &cancellation).map(Int.init)
}

/// How many items of each group a schedule has.
func groupCounts(_ schedule: some Sequence<Int>, groups: Int) -> [Int] {
    var counts = Array(repeating: 0, count: groups)
    for group in schedule {
        counts[group] += 1
    }
    return counts
}
