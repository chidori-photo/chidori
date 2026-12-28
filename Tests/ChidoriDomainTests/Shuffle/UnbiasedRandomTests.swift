// Covers features/browsing/shuffle.feature: the random numbers behind
// "The same seed gives the same order" and "A plain shuffle has no favorites".
import Testing
@testable import ChidoriDomain

/// The expected numbers come from a separate model of the algorithm,
/// `scripts/shuffle-model.py`, not from this code. If they change, every seed gives
/// another order, and `ShuffleConfiguration.algorithmVersion` must go up.
@Test(arguments: [
    (1, [0, 0, 0, 0, 0, 0]),
    (2, [1, 0, 0, 0, 0, 1]),
    (6, [4, 0, 1, 2, 0, 5]),
    (1_000, [741, 159, 278, 344, 38, 868]),
    // Almost half of all random numbers must be drawn again for this bound.
    ((1 << 63) + 1, [
        1_474_913_046_063_446_145, 8_007_990_562_831_494_531, 2_014_432_356_388_812_462,
        7_384_525_663_493_887_954, 3_135_310_438_806_241_002, 5_704_490_196_125_334_487,
    ]),
    (UInt64.max, [
        13_679_457_532_755_275_412, 2_949_826_092_126_892_290, 5_139_283_748_462_763_857,
        6_349_198_060_258_255_763, 701_532_786_141_963_249, 16_015_981_125_662_989_061,
    ]),
] as [(UInt64, [UInt64])])
func numbersBelowABoundNeverChange(bound: UInt64, expected: [UInt64]) {
    var random = SplitMix64(seed: 42)
    #expect(expected.map { _ in random.number(below: bound) } == expected)
}

@Test func numbersBelowABoundHaveNoModuloBias() {
    // 2^64 random numbers don't divide evenly among 3 * 2^62 results. Without
    // drawing again, every third result would come up twice as often as the
    // others: 15,000 times instead of 10,000.
    let bound: UInt64 = 3 << 62
    var random = SplitMix64(seed: 1)
    let numbers = (0..<30_000).map { _ in random.number(below: bound) }
    #expect(numbers.allSatisfy { $0 < bound })
    var counts = [0, 0, 0]
    for number in numbers {
        counts[Int(number % 3)] += 1
    }
    // The standard deviation is 82; the tolerance is about five of them.
    for count in counts {
        #expect(abs(count - 10_000) < 400, "\(counts)")
    }
}

@Test func theShuffleOfAnArrayNeverChanges() throws {
    var random = SplitMix64(seed: 42)
    var cancellation = CancellationCheck {}
    var numbers = Array(0..<10)
    try random.shuffle(&numbers, in: 0..<10, cancellation: &cancellation)
    #expect(numbers == [8, 3, 6, 5, 4, 0, 9, 2, 1, 7])
}

@Test func shufflingARangeLeavesTheRestAlone() throws {
    var random = SplitMix64(seed: 42)
    var cancellation = CancellationCheck {}
    var numbers = Array(0..<100)
    try random.shuffle(&numbers, in: 20..<60, cancellation: &cancellation)
    #expect(Array(numbers[..<20]) == Array(0..<20))
    #expect(Array(numbers[60...]) == Array(60..<100))
    #expect(Array(numbers[20..<60]) != Array(20..<60))
    #expect(numbers.sorted() == Array(0..<100))
}

@Test func everyOrderOfFourIsEquallyLikely() throws {
    var random = SplitMix64(seed: 7)
    var cancellation = CancellationCheck {}
    var counts: [[Int]: Int] = [:]
    for _ in 0..<24_000 {
        var numbers = [0, 1, 2, 3]
        try random.shuffle(&numbers, in: 0..<4, cancellation: &cancellation)
        counts[numbers, default: 0] += 1
    }
    #expect(counts.count == 24)
    // 1,000 expected each, with a standard deviation of 31.
    for (order, count) in counts {
        #expect(abs(count - 1_000) < 160, "\(order): \(count)")
    }
}

@Test func longLoopsAskRegularlyWhetherToStop() throws {
    struct Stopped: Error {}
    // A class, because the closure and the test must share one counter.
    final class Counter { var calls = 0 }
    let counter = Counter()
    var cancellation = CancellationCheck {
        counter.calls += 1
        if counter.calls == 3 { throw Stopped() }
    }
    var random = SplitMix64(seed: 1)
    var numbers = Array(0..<100_000)
    #expect(throws: Stopped.self) {
        try random.shuffle(&numbers, in: 0..<100_000, cancellation: &cancellation)
    }
    #expect(counter.calls == 3)
}
