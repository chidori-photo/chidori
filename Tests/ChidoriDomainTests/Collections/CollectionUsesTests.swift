// Covers how loops are found in features/collections/smart-collections.feature.
import Testing
import ChidoriDomain

@Test func aLoopNamesTheCollectionsOnTheShortestWay() {
    let uses = CollectionUses([1: [2], 2: [3, 4], 3: [5], 4: [5], 5: [6]])
    #expect(uses.loop(from: 1, using: [1]) == [1])
    #expect(uses.loop(from: 2, using: [1]) == [2, 1])
    #expect(uses.loop(from: 6, using: [1]) == [6, 1, 2, 3, 5])
    // The other rule leads to the same collection, and is nearer.
    #expect(uses.loop(from: 6, using: [1, 4]) == [6, 4, 5])
    // Two ways to the same collection are no loop.
    #expect(uses.loop(from: 1, using: [2, 3, 4, 5, 6]) == nil)
    #expect(uses.loop(from: 7, using: [1]) == nil)
    #expect(uses.loop(from: 7, using: []) == nil)
}

/// The rules that a collection has now are replaced, so they don't count.
@Test func onlyTheNewRulesOfTheCollectionCount() {
    let uses = CollectionUses([1: [2], 2: [3]])
    #expect(uses.loop(from: 2, using: [4]) == nil)
    #expect(uses.loop(from: 3, using: [1]) == [3, 1, 2])
}

/// Only a damaged catalog has one.
@Test func aLoopThatIsThereAlreadyIsNotFollowedForever() {
    let uses = CollectionUses([1: [2], 2: [1], 3: [3]])
    #expect(uses.loop(from: 4, using: [1, 3]) == nil)
}

/// Compared with a slow search that takes away one step at a time.
@Test func randomCollectionsOnlyUseEachOtherWithoutLoops() throws {
    var random = SplitMix64(seed: 3)
    var loops = 0
    for _ in 0..<2_000 {
        let ids = Array(1...Int64.random(in: 1...7, using: &random))
        var uses: [Int64: Set<Int64>] = [:]
        for id in ids {
            // Later ones only use earlier ones, so there is no loop yet.
            uses[id] = Set(ids.filter { $0 < id && Int.random(in: 0..<3, using: &random) == 0 })
        }
        let id = try #require(ids.randomElement(using: &random))
        let new = Set(ids.filter { _ in Int.random(in: 0..<4, using: &random) == 0 })

        func reaches(_ start: Int64, steps: Int) -> Bool {
            start == id || (steps > 0 && uses[start, default: []].contains { reaches($0, steps: steps - 1) })
        }
        let loop = CollectionUses(uses).loop(from: id, using: new)
        #expect((loop != nil) == new.contains { reaches($0, steps: ids.count) })
        guard let loop else { continue }
        loops += 1
        // Every step of the way is really there, back to the start.
        uses[id] = new
        #expect(loop.first == id && Set(loop).count == loop.count)
        for (user, used) in zip(loop, loop.dropFirst() + [id]) {
            #expect(uses[user]?.contains(used) == true)
        }
    }
    #expect((300...1_700).contains(loops))
}

@Test func collectionsComeAfterThoseTheyUse() {
    let uses = CollectionUses([1: [5, 2], 2: [3, 4], 4: [3], 6: [1], 7: [8], 8: [7]])
    #expect(uses.needed(for: 1) == [1, 2, 3, 4, 5])
    #expect(uses.order(of: uses.needed(for: 1)) == [3, 5, 4, 2, 1])
    #expect(uses.order(of: uses.needed(for: 3)) == [3])
    // A loop ends the search, and has no order.
    #expect(uses.needed(for: 7) == [7, 8])
    #expect(uses.order(of: [7, 8]) == nil)
}
