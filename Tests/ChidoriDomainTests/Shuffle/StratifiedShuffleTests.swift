// Covers features/browsing/shuffle.feature: "Stratified shuffle takes one photo
// of every group per round".
import Testing
@testable import ChidoriDomain

@Test func everyRoundHasOnePhotoOfEachGroupWithPhotosLeft() throws {
    let sizes = [1_000, 100, 10, 2]
    let schedule = try stratifiedSchedule(sizes: sizes, seed: 1)
    #expect(groupCounts(schedule, groups: 4) == sizes)
    #expect(isInRounds(schedule))
    // The same in the numbers of the scenario.
    for round in 0..<2 {
        #expect(schedule[round * 4..<round * 4 + 4].sorted() == [0, 1, 2, 3])
    }
    for round in 0..<8 {
        #expect(schedule[8 + round * 3..<8 + round * 3 + 3].sorted() == [0, 1, 2])
    }
    #expect(schedule.suffix(900).allSatisfy { $0 == 0 })
}

@Test func everyPlaceInARoundIsOpenToEveryGroup() throws {
    // Only groups of equal size, so all have the same rounds. Counts how often
    // each group is at each place, for the first and a later round.
    let groups = 4
    var counts = Array(repeating: Array(repeating: 0, count: groups), count: groups)
    for seed in UInt64(0)..<2_000 {
        let schedule = try stratifiedSchedule(sizes: [3, 3, 3, 3], seed: seed)
        for round in [0, 2] {
            for place in 0..<groups {
                counts[place][schedule[round * groups + place]] += 1
            }
        }
    }
    for count in counts.joined() {
        // 1,000 expected, with a standard deviation of 27.
        #expect(abs(count - 1_000) < 140, "\(counts)")
    }
}

@Test func roundsAreShuffledAnew() throws {
    let schedule = try stratifiedSchedule(sizes: Array(repeating: 50, count: 10), seed: 3)
    let rounds = stride(from: 0, to: 500, by: 10).map { Array(schedule[$0..<$0 + 10]) }
    #expect(Set(rounds).count == 50)
}

@Test func usedUpGroupsCostNoTime() throws {
    // If the 2,000 groups of one were still shuffled in every later round, this
    // would take 4 million steps instead of 8,000.
    final class Counter { var calls = 0 }
    let counter = Counter()
    var random = SplitMix64(seed: 1)
    var cancellation = CancellationCheck { counter.calls += 1 }
    var rounds = BranchRounds(groupSizes: [2_000] + Array(repeating: 1, count: 2_000))
    _ = try rounds.schedule(random: &random, cancellation: &cancellation)
    #expect(counter.calls * CancellationCheck.interval < 20_000)
}
