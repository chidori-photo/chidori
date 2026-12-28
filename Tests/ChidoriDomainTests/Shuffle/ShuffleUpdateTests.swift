// Covers features/browsing/shuffle.feature: "An open shuffle stays calm while
// photos come and go".
import Testing
import ChidoriDomain

private let seed = ShuffleSeed(rawValue: 2_026)

private func updated(
    _ order: [Int64], removing removed: Set<Int64> = [], adding added: [Int64] = []
) throws -> [Int64] {
    try Shuffle.updatedOrder(order, removing: removed, adding: added, seed: seed)
}

@Test func anUnchangedPopulationKeepsItsOrder() throws {
    #expect(try updated([5, 3, 9]) == [5, 3, 9])
    #expect(try updated([]) == [])
}

@Test func photosThatAreGoneLeaveTheOthersInOrder() throws {
    #expect(try updated([5, 3, 9, 1, 7], removing: [5, 9]) == [3, 1, 7])
    #expect(try updated([5, 3], removing: [3, 5]) == [])
    // Never was in this order.
    #expect(try updated([5, 3], removing: [8]) == [5, 3])
}

@Test func newPhotosFollowAtTheEndShuffled() throws {
    let established = Array(Int64(1)...100).reversed() as [Int64]
    let arrivals = Array(Int64(200)...260)
    let order = try updated(established, adding: arrivals)
    #expect(Array(order.prefix(100)) == established)
    #expect(order.dropFirst(100).sorted() == arrivals)
    #expect(Array(order.dropFirst(100)) != arrivals)
    // Neither the order of the new ones nor a repeated one makes a difference.
    #expect(try updated(established, adding: arrivals.reversed() + [200, 230]) == order)
}

/// Golden orders of version 1, from the same model as those of the strategies,
/// `scripts/shuffle-model.py`.
@Test func updatesOfVersionOneNeverChange() throws {
    #expect(try updated([5, 3, 9, 1, 7], removing: [9], adding: [10, 11, 12, 14]) == [5, 3, 1, 7, 14, 11, 10, 12])
    #expect(
        try updated([5, 3, 9, 1, 7], removing: [9, 3], adding: [12, 3, 11, 1, 10, 12, 14]) == [5, 1, 7, 10, 3, 12, 14, 11])
}

@Test func anAddedPhotoThatIsAlreadyThereKeepsItsPlace() throws {
    #expect(try updated([5, 3, 9], adding: [3]) == [5, 3, 9])
    #expect(try updated([5, 3, 9], adding: [3, 8]) == [5, 3, 9, 8])
}

@Test func aPhotoThatComesBackFollowsAtTheEnd() throws {
    let without = try updated([5, 3, 9], removing: [3])
    #expect(try updated(without, adding: [3]) == [5, 9, 3])
    // The same if both happened since the last look.
    #expect(try updated([5, 3, 9], removing: [3], adding: [3]) == [5, 9, 3])
}

/// Where the items of a batch went, as places in the sorted batch.
private func pattern(_ batch: [Int64], in order: [Int64]) -> [Int?] {
    let sorted = batch.sorted()
    return order.suffix(batch.count).map { sorted.firstIndex(of: $0) }
}

@Test func everyBatchOfNewPhotosHasAPatternOfItsOwn() throws {
    // While a folder is indexed, photos arrive in many batches of the same size.
    let established = Array(Int64(1)...99)
    let first = Array(Int64(100)..<150)
    let second = Array(Int64(200)..<250)
    var order = try updated(established, adding: first)
    let firstPattern = pattern(first, in: order)
    order = try updated(order, adding: second)
    #expect(pattern(second, in: order) != firstPattern)

    // Photo 100 leaves and comes back with 49 others. So the batch starts with the
    // same ID as the first one, and has the same size.
    let third = [100] + Array(Int64(300)..<349)
    order = try updated(order, removing: [100])
    order = try updated(order, adding: third)
    #expect(pattern(third, in: order) != firstPattern)
    // Also if the order is as long as it was before the first batch.
    #expect(pattern(third, in: try updated(established, adding: third)) != firstPattern)
}

@Test func everyNewPhotoIsEquallyLikelyToComeFirst() throws {
    var counts: [Int64: Int] = [:]
    for seed in UInt64(0)..<4_000 {
        let order = try Shuffle.updatedOrder(
            [1], removing: [], adding: [2, 3, 4, 5], seed: ShuffleSeed(rawValue: seed))
        counts[order[1], default: 0] += 1
    }
    for id in Int64(2)...5 {
        // 1,000 expected, with a standard deviation of 27.
        #expect(abs(counts[id, default: 0] - 1_000) < 140, "\(counts)")
    }
}

@Test func anUpdateCanBeCanceled() {
    struct Stopped: Error {}
    // Stops only after more items than one check covers.
    var calls = 0
    #expect(throws: Stopped.self) {
        try Shuffle.updatedOrder(Array(1...20_000), removing: [1], adding: [], seed: seed) {
            calls += 1
            if calls == 3 { throw Stopped() }
        }
    }
}
