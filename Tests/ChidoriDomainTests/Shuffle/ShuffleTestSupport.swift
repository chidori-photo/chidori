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

/// Whether a sequence consists of rounds: each has every group with items left
/// exactly once. The group sizes are counted from the sequence itself.
func isInRounds(_ schedule: [Int]) -> Bool {
    var remaining: [Int: Int] = [:]
    for group in schedule {
        remaining[group, default: 0] += 1
    }
    var start = 0
    while start < schedule.count {
        let expected = Set(remaining.filter { $0.value > 0 }.keys)
        let round = schedule[start..<min(start + expected.count, schedule.count)]
        guard round.count == expected.count, Set(round) == expected else { return false }
        for group in round {
            remaining[group, default: 0] -= 1
        }
        start += expected.count
    }
    return true
}
