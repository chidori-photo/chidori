// Covers features/browsing/shuffle.feature: "Weighted shuffle lets me choose
// how much to balance".
import Foundation
import Testing
@testable import ChidoriDomain

private func weightedSchedule(sizes: [Int], strength: Double, seed: UInt64) throws -> [Int] {
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck {}
    return try WeightedSchedule.make(
        groupSizes: sizes, strength: #require(ShuffleStrength(strength)),
        random: &random, cancellation: &cancellation
    ).map(Int.init)
}

@Test(arguments: [(0, 0.9), (0.5, 0.75), (1, 0.5)])
func theStrengthDecidesHowOftenALargeGroupComesFirst(strength: Double, share: Double) throws {
    // Only the start of the order counts, so the weights are asked directly.
    let strength = try #require(ShuffleStrength(strength))
    let tree = WeightTree([900, 100].map { WeightedSchedule.weight(remaining: $0, strength: strength) })
    var random = SplitMix64(seed: 11)
    let picks = 20_000
    let large = (0..<picks).count { _ in tree.index(at: random.number(below: tree.total)) == 0 }
    // The standard deviation is at most 0.0036.
    #expect(abs(Double(large) / Double(picks) - share) < 0.015)
}

@Test func strengthZeroMakesEveryOrderOfGroupsEquallyLikely() throws {
    // Like a uniform shuffle: groups of 3, 2 and 1 items have 6!/(3! 2! 1!) = 60
    // different schedules, each with the same chance.
    var counts: [[Int]: Int] = [:]
    for seed in UInt64(0)..<12_000 {
        counts[try weightedSchedule(sizes: [3, 2, 1], strength: 0, seed: seed), default: 0] += 1
    }
    #expect(counts.count == 60)
    // 200 expected each, with a standard deviation of 14.
    for (schedule, count) in counts {
        #expect(abs(count - 200) < 75, "\(schedule): \(count)")
    }
}

@Test func strengthOneGivesEveryGroupTheSameChanceAtEveryPick() throws {
    // None of the groups can be used up within 5 picks.
    let sizes = [5, 50, 500]
    var counts = Array(repeating: [0, 0, 0], count: 5)
    for seed in UInt64(0)..<3_000 {
        let schedule = try weightedSchedule(sizes: sizes, strength: 1, seed: seed)
        for place in 0..<5 {
            counts[place][schedule[place]] += 1
        }
    }
    for count in counts.joined() {
        // 1,000 expected, with a standard deviation of 26.
        #expect(abs(count - 1_000) < 140, "\(counts)")
    }
}

@Test func usedUpGroupsHaveNoWeightAndOthersAlwaysHaveSome() throws {
    for value in [0, 0.001, 0.5, 0.999_999, 1] {
        let strength = try #require(ShuffleStrength(value))
        #expect(WeightedSchedule.weight(remaining: 0, strength: strength) == 0)
        var smaller: UInt64 = 1
        for remaining in [1, 2, 1_000, 1_000_000, 1_000_000_000] {
            let weight = WeightedSchedule.weight(remaining: remaining, strength: strength)
            #expect(weight >= smaller)
            smaller = weight
        }
    }
}

@Test func bothEndsOfTheScaleAreExact() throws {
    let zero = try #require(ShuffleStrength(0))
    let one = try #require(ShuffleStrength(1))
    let unit = WeightedSchedule.weight(remaining: 1, strength: one)
    for remaining in Array(1...1_000) + [999_983, 3_500_000, 3_500_001] {
        #expect(WeightedSchedule.weight(remaining: remaining, strength: zero) == UInt64(remaining) * unit)
        #expect(WeightedSchedule.weight(remaining: remaining, strength: one) == unit)
    }
}

@Test func weightsBetweenTheEndsAreRounded() throws {
    // The square root of 3 is 1,816,186.9 units of 1/2^20. Cutting off the rest
    // instead would change orders.
    let half = try #require(ShuffleStrength(0.5))
    #expect(WeightedSchedule.weight(remaining: 3, strength: half) == 1_816_187)
}

@Test func weightsStayExactOverAMillionChanges() throws {
    // One huge group, some middle ones and many of one item, until all are empty.
    let sizes = [900_000, 60_000, 30_000, 9_000] + Array(repeating: 1, count: 1_000)
    let strength = try #require(ShuffleStrength(0.5))
    func weight(_ remaining: Int) -> UInt64 {
        WeightedSchedule.weight(remaining: remaining, strength: strength)
    }
    var remaining = sizes
    var tree = WeightTree(sizes.map(weight))
    var random = SplitMix64(seed: 5)
    var wrongPicks = 0
    var wrongTotals = 0
    for step in 0..<1_000_000 {
        let position = random.number(below: tree.total)
        let group = tree.index(at: position)
        if remaining[group] == 0 { wrongPicks += 1 }
        // Adding up all weights is slow, so only now and then.
        if step.isMultiple(of: 10_007) {
            let weights = remaining.map(weight)
            let start = weights[..<group].reduce(0, +)
            if !(start..<start + weights[group]).contains(position) { wrongPicks += 1 }
            if tree.total != weights.reduce(0, +) { wrongTotals += 1 }
        }
        remaining[group] -= 1
        tree.lower(group, to: weight(remaining[group]))
    }
    #expect(wrongPicks == 0)
    #expect(wrongTotals == 0)
    #expect(tree.total == 0)
}

@Test func everyPositionFindsItsWeight() {
    // Sizes around powers of two, where the search starts with another step.
    for count in 1...17 {
        let weights = (0..<count).map { UInt64($0 % 3) + ($0 == count - 1 ? 1 : 0) }
        let tree = WeightTree(weights)
        let expected = weights.enumerated().flatMap { index, weight in
            Array(repeating: index, count: Int(weight))
        }
        #expect((0..<tree.total).map(tree.index(at:)) == expected)
    }
}
