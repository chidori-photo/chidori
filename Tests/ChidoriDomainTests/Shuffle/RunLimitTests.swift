// Covers features/browsing/shuffle.feature: "The number of photos in a row from
// one group can be limited".
import Testing
@testable import ChidoriDomain

/// A plain shuffle of group numbers, which has runs of every length.
private func shuffledSchedule(sizes: [Int], seed: UInt64) throws -> [Int32] {
    var schedule = sizes.enumerated().flatMap { Array(repeating: Int32($0), count: $1) }
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck {}
    try random.shuffle(&schedule, in: schedule.indices, cancellation: &cancellation)
    return schedule
}

private func limited(_ schedule: [Int32], sizes: [Int], to limit: Int) throws -> [Int32] {
    var cancellation = CancellationCheck {}
    return try RunLimit.apply(
        #require(ShuffleRunLimit(limit)), to: schedule, groupSizes: sizes,
        cancellation: &cancellation)
}

private func longestRun(_ schedule: [Int32]) -> Int {
    var longest = 0
    var length = 0
    for (index, group) in schedule.enumerated() {
        length = index > 0 && schedule[index - 1] == group ? length + 1 : 1
        longest = max(longest, length)
    }
    return longest
}

private func canHold(_ counts: [Int], limit: Int) -> Bool {
    let largest = counts.max() ?? 0
    return largest <= limit * (counts.reduce(0, +) - largest + 1)
}

/// The rule as the decision states it, written for clarity instead of speed: it
/// counts and searches everything that is left in every step.
private func limitedSlowly(_ schedule: [Int32], sizes: [Int], to limit: Int) throws -> [Int32] {
    var left = schedule
    var result: [Int32] = []
    while !left.isEmpty {
        let counts = groupCounts(left.map(Int.init), groups: sizes.count)
        let largest = try #require(counts.max())
        let others = left.count - largest
        let canBeHeld = canHold(counts, limit: limit)
        let gaps = Double(others + 1)
        let longest = canBeHeld ? limit : Int((Double(largest) / gaps).rounded(.up))
        let end = result.suffix(longest)
        let blocked = end.count == longest && Set(end).count == 1 ? end.first : nil

        var index = left.firstIndex { $0 != blocked }
        if canBeHeld, largest > limit * others {
            let group = Int32(try #require(counts.firstIndex(of: largest)))
            if group != blocked { index = left.firstIndex(of: group) }
        }
        result.append(left.remove(at: index ?? 0))
    }
    return result
}

@Test(arguments: [
    ([500, 500], 2), ([600, 400], 2), ([500, 500], 1), ([40, 30, 20], 1),
    ([1_000, 1_000, 1_000], 1), ([667, 333], 2), ([668, 333], 2), ([51, 50], 1), ([7], 7),
] as [([Int], Int)])
func aLimitThatCanBeHeldIsHeldToTheEnd(sizes: [Int], limit: Int) throws {
    for seed in UInt64(0)..<10 {
        // A plain shuffle, and rounds that leave the largest group for the end.
        let schedules = [
            try shuffledSchedule(sizes: sizes, seed: seed),
            try stratifiedSchedule(sizes: sizes, seed: seed).map(Int32.init),
        ]
        for schedule in schedules {
            let result = try limited(schedule, sizes: sizes, to: limit)
            #expect(groupCounts(result.map(Int.init), groups: sizes.count) == sizes)
            #expect(longestRun(result) <= limit)
        }
    }
}

@Test func aLimitThatCannotBeHeldKeepsTheBalance() throws {
    // The rounds are balanced for as long as they can be. If the limit made the
    // largest group go first, 35 of the first 40 would come from it, not 14.
    let sizes = [1_000, 100, 10, 2]
    for seed in UInt64(0)..<10 {
        let schedule = try stratifiedSchedule(sizes: sizes, seed: seed).map(Int32.init)
        let result = try limited(schedule, sizes: sizes, to: 2)
        #expect(result.prefix(200).count { $0 == 0 } == schedule.prefix(200).count { $0 == 0 })
        #expect(longestRun(result) <= longestRun(schedule))
    }
}

@Test func aLimitThatCannotBeHeldStillShortensRuns() throws {
    // 800 items in the 201 gaps that 200 others leave: some run has at least 4.
    // Without a limit the longest is about 30. Only looking at the current run
    // would end with about 400.
    var unlimited = 0
    var result = 0
    for seed in UInt64(0)..<20 {
        let schedule = try shuffledSchedule(sizes: [800, 200], seed: seed)
        unlimited += longestRun(schedule)
        result += longestRun(try limited(schedule, sizes: [800, 200], to: 2))
    }
    #expect(unlimited > 20 * 20)
    #expect(result < 20 * 15, "average \(result / 20)")
}

@Test func generatedGroupsKeepTheirItemsAndTheLimit() throws {
    var random = SplitMix64(seed: 99)
    var held = 0
    for seed in UInt64(0)..<600 {
        // Few and small groups meet the difficult cases more often.
        let sizes = (0...random.number(below: 5)).map { _ in Int(random.number(below: 12)) + 1 }
        let limit = Int(random.number(below: 4)) + 1
        let schedule = try shuffledSchedule(sizes: sizes, seed: seed)
        let result = try limited(schedule, sizes: sizes, to: limit)
        #expect(try result == limitedSlowly(schedule, sizes: sizes, to: limit), "\(sizes), \(limit)")
        #expect(groupCounts(result.map(Int.init), groups: sizes.count) == sizes)
        if canHold(sizes, limit: limit) {
            held += 1
            #expect(longestRun(result) <= limit, "\(sizes), \(limit)")
        }
    }
    // Both kinds must be among the generated cases.
    #expect((100...500).contains(held))
}

@Test func anOrderWithinTheLimitStaysAsItIs() throws {
    let schedule: [Int32] = [0, 0, 1, 2, 2, 1, 0, 1]
    #expect(try limited(schedule, sizes: [3, 3, 2], to: 2) == schedule)
    // The largest possible limit must not overflow a multiplication.
    #expect(try limited(schedule, sizes: [3, 3, 2], to: .max) == schedule)
    #expect(try limited([], sizes: [], to: 1) == [])
}

@Test func aPostponedItemFollowsAsSoonAsTheLimitAllows() throws {
    // The third 0 waits for the 1, and then comes before the 2.
    let schedule: [Int32] = [0, 0, 0, 1, 2, 1, 2]
    #expect(try limited(schedule, sizes: [3, 2, 2], to: 2) == [0, 0, 1, 0, 2, 1, 2])
}
