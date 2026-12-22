// Covers features/browsing/shuffle.feature: "An open shuffle stays calm while
// photos come and go".
import Testing
import ChidoriDomain

private let seed = ShuffleSeed(rawValue: 2_026)

@Test func anUnchangedPopulationKeepsItsOrder() throws {
    #expect(try Shuffle.updatedOrder([5, 3, 9], population: [3, 5, 9], seed: seed) == [5, 3, 9])
    #expect(try Shuffle.updatedOrder([], population: [], seed: seed) == [])
}

@Test func photosThatAreGoneLeaveTheOthersInOrder() throws {
    #expect(try Shuffle.updatedOrder([5, 3, 9, 1, 7], population: [1, 3, 7], seed: seed) == [3, 1, 7])
    #expect(try Shuffle.updatedOrder([5, 3], population: [], seed: seed) == [])
}

@Test func newPhotosFollowAtTheEndShuffled() throws {
    let established = Array(Int64(1)...100).reversed() as [Int64]
    let arrivals = Array(Int64(200)...260)
    let updated = try Shuffle.updatedOrder(
        established, population: Set(established + arrivals), seed: seed)
    #expect(Array(updated.prefix(100)) == established)
    #expect(updated.dropFirst(100).sorted() == arrivals)
    #expect(Array(updated.dropFirst(100)) != arrivals)
    let again = try Shuffle.updatedOrder(
        established, population: Set(established + arrivals), seed: seed)
    #expect(updated == again)
}

@Test func asManyPhotosArriveAsLeave() throws {
    // Counting them alone would miss this change. Golden order of version 1.
    let updated = try Shuffle.updatedOrder(
        [5, 3, 9, 1, 7], population: [1, 3, 5, 7, 10, 11, 12, 14], seed: seed)
    #expect(updated == [5, 3, 1, 7, 12, 11, 10, 14])
    #expect(try Shuffle.updatedOrder([5, 3], population: [5, 8], seed: seed) == [5, 8])
}

@Test func everyBatchOfNewPhotosHasAnOrderOfItsOwn() throws {
    // While a folder is indexed, photos arrive in many batches of similar size.
    // Compares the pattern of two batches of 50, not their IDs.
    var order: [Int64] = []
    var patterns: [[Int64]] = []
    for batch in Int64(0)..<2 {
        let first = batch * 50 + 1
        order = try Shuffle.updatedOrder(
            order, population: Set(order + Array(first..<first + 50)), seed: seed)
        patterns.append(order.suffix(50).map { $0 - first })
    }
    #expect(patterns[0] != patterns[1])
}

@Test func everyNewPhotoIsEquallyLikelyToComeFirst() throws {
    var counts: [Int64: Int] = [:]
    for seed in UInt64(0)..<4_000 {
        let order = try Shuffle.updatedOrder(
            [1], population: [1, 2, 3, 4, 5], seed: ShuffleSeed(rawValue: seed))
        counts[order[1], default: 0] += 1
    }
    for id in Int64(2)...5 {
        // 1,000 expected, with a standard deviation of 27.
        #expect(abs(counts[id, default: 0] - 1_000) < 140, "\(counts)")
    }
}
