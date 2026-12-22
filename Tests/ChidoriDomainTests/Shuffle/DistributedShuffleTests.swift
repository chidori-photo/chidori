// Covers features/browsing/shuffle.feature: "Distributed shuffle spreads each
// group over the whole order".
import Testing
@testable import ChidoriDomain

private let sizes = [5_000, 700, 60, 10, 10, 2, 1]

private func marks(seed: UInt64) throws -> [DistributedSchedule.Mark] {
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck {}
    return try DistributedSchedule.marks(
        groupSizes: sizes, random: &random, cancellation: &cancellation)
}

private func schedule(seed: UInt64) throws -> [Int] {
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck {}
    return try DistributedSchedule.make(
        groupSizes: sizes, random: &random, cancellation: &cancellation
    ).map(Int.init)
}

@Test func everyItemLiesInItsOwnPartOfTheScale() throws {
    for seed in UInt64(0)..<5 {
        let marks = try marks(seed: seed)
        for (group, size) in sizes.enumerated() {
            let positions = marks.filter { $0.group == group }.map(\.position)
            #expect(positions.count == size)
            // From this follow both promises of the decision. Neighbors are in
            // neighboring parts, so they are less than 2/n apart, and a stretch
            // as long as one part touches at most two of them.
            for (part, position) in positions.enumerated() {
                #expect(position >= Double(part) / Double(size))
                #expect(position <= Double(part + 1) / Double(size))
            }
            for (position, next) in zip(positions, positions.dropFirst()) {
                #expect(next - position < 2 / Double(size))
            }
            for (position, third) in zip(positions, positions.dropFirst(2)) {
                #expect(third - position > 1 / Double(size))
            }
        }
    }
}

@Test func thePlaceInTheOrderFollowsTheScale() throws {
    // Below any position, each group has less than one item more or less than its
    // share. So an item's place is off by less than the number of groups.
    let itemCount = sizes.reduce(0, +)
    for seed in UInt64(0)..<5 {
        let sorted = try marks(seed: seed).sorted { $0.position < $1.position }
        #expect(sorted.map { Int($0.group) } == (try schedule(seed: seed)))
        for (place, mark) in sorted.enumerated() {
            let expected = mark.position * Double(itemCount)
            #expect(abs(Double(place) - expected) < Double(sizes.count))
        }
    }
}

@Test func aSmallGroupIsSpreadFromStartToEnd() throws {
    // Group 3 has 10 items among 5,783: one in each tenth of the order, give or
    // take the 7 places that the test above allows.
    let tenth = Double(sizes.reduce(0, +)) / 10
    for seed in UInt64(0)..<20 {
        let places = try schedule(seed: seed).enumerated().filter { $0.element == 3 }.map(\.offset)
        for (part, place) in places.enumerated() {
            #expect(Double(place) > Double(part) * tenth - 7)
            #expect(Double(place) < Double(part + 1) * tenth + 7)
        }
    }
}

@Test func groupsOfTheSameSizeDoNotTakeTurnsInAFixedOrder() throws {
    // Two groups of 1,000: in each part either may come first. With one random
    // number per group it would always be the same one.
    var random = SplitMix64(seed: 2)
    var cancellation = CancellationCheck {}
    let schedule = try DistributedSchedule.make(
        groupSizes: [1_000, 1_000], random: &random, cancellation: &cancellation)
    let firstGroupLeads = stride(from: 0, to: 2_000, by: 2).count { schedule[$0] == 0 }
    // 500 expected, with a standard deviation of 16.
    #expect(abs(firstGroupLeads - 500) < 80)
}

@Test func evenSortingCanBeCanceled() throws {
    // Placing 20,000 items takes 20,000 steps; sorting them over 200,000.
    final class Counter { var calls = 0 }
    let counter = Counter()
    var random = SplitMix64(seed: 2)
    var cancellation = CancellationCheck { counter.calls += 1 }
    _ = try DistributedSchedule.make(
        groupSizes: [10_000, 10_000], random: &random, cancellation: &cancellation)
    #expect(counter.calls * CancellationCheck.interval > 60_000)
}
