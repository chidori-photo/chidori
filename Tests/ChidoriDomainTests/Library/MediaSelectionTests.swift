// Scenarios: features/browsing/selection.feature, features/browsing/loupe-view.feature
import Testing
import ChidoriDomain

private let order: [Int64] = [10, 3, 7, 1, 9, 4]

private func selection(_ ids: Set<Int64>, active: Int64) -> MediaSelection {
    MediaSelection(ids, activeID: active)
}

@Test func aSelectionHasAnActiveItemExactlyWhenItIsNotEmpty() {
    #expect(MediaSelection().activeID == nil && MediaSelection().isEmpty)
    #expect(MediaSelection(3).activeID == 3 && MediaSelection(3).itemIDs == [3])
    #expect(selection([1], active: 3).itemIDs == [1, 3])
}

@Test func choosingASelectedItemKeepsTheOthers() {
    var chosen = selection([3, 7], active: 3)
    chosen.choose(7)
    #expect(chosen == selection([3, 7], active: 7))
    chosen.choose(9)
    #expect(chosen == MediaSelection(9))
}

@Test func togglingKeepsTheActiveItemUntilItLeaves() {
    var toggled = MediaSelection()
    toggled.toggle(7, in: order)
    #expect(toggled == MediaSelection(7))
    toggled.toggle(4, in: order)
    toggled.toggle(10, in: order)
    #expect(toggled == selection([10, 7, 4], active: 7))
    var middle = selection([10, 3, 7, 9, 4], active: 7)
    middle.toggle(7, in: order)
    #expect(middle.activeID == 9)
    // The next one in the order follows, or else the one before.
    toggled.toggle(7, in: order)
    #expect(toggled == selection([10, 4], active: 4))
    toggled.toggle(4, in: order)
    #expect(toggled == MediaSelection(10))
    toggled.toggle(10, in: order)
    #expect(toggled == MediaSelection())
}

@Test func aRangeFollowsTheOrderInBothDirections() {
    var range = MediaSelection(7)
    range.extend(to: 9, in: order)
    #expect(range.itemIDs == [7, 1, 9] && range.activeID == 7)
    range.extend(to: 1, in: order)
    #expect(range.itemIDs == [7, 1], "gets shorter")
    range.extend(to: 10, in: order)
    #expect(range.itemIDs == [7, 3, 10], "turns around")
    #expect(range.activeID == 7)
}

@Test func aRangeKeepsWhatIsSelectedElsewhere() {
    var range = MediaSelection(7)
    range.toggle(4, in: order)
    range.extend(to: 1, in: order)
    range.extend(to: 3, in: order)
    #expect(range.itemIDs == [3, 7, 4])
}

@Test func aRangeWithoutAStartSelectsOneItem() {
    var range = MediaSelection()
    range.extend(to: 9, in: order)
    #expect(range == MediaSelection(9))
}

/// In another order, other items are between the ends.
@Test func anEndedRangeStaysSelectedWhenTheNextOneBegins() {
    var range = MediaSelection(7)
    range.extend(to: 9, in: order)
    range.endRange()
    range.extend(to: 3, in: [7, 3, 4, 1, 9, 10])
    #expect(range.itemIDs == [7, 1, 9, 3])
}

@Test func selectingAllKeepsTheActiveItem() {
    var all = MediaSelection(9)
    all.selectAll(in: order, activating: 3)
    #expect(all == selection(Set(order), active: 9))
    all = MediaSelection()
    all.selectAll(in: order, activating: 3)
    #expect(all.activeID == 3)
    all = MediaSelection()
    all.selectAll(in: order)
    #expect(all.activeID == 10)
    all.selectAll(in: [])
    #expect(all == MediaSelection())
}

@Test func itemsThatAreGoneLeaveTheSelection() {
    var kept = selection([3, 7, 4], active: 7)
    #expect(kept.follow(from: order, to: [4, 3, 7, 10, 11]).isEmpty)
    #expect(kept == selection([3, 7, 4], active: 7))
    #expect(kept.follow(from: order, to: [10, 3, 1, 9, 4]) == [7])
    #expect(kept == selection([3, 4], active: 4), "the next one is active")
    #expect(kept.follow(from: order, to: [10]) == [3, 4])
    #expect(kept == MediaSelection())
}

/// The items that are left can have another order, and new ones among them.
@Test func theNextItemIsSelectedIfNoneIsLeft() throws {
    let all = try MediaIDSnapshot(folderID: 1, itemIDs: order)
    for (item, new, next) in [
        (Int64(7), [9, 11, 1, 10], Int64(1)), (9, [1, 11, 10], 1), (7, [11, 10], 10), (7, [11], nil), (12, [10], nil),
    ] as [(Int64, [Int64], Int64?)] {
        var selected = MediaSelection(item)
        #expect(selected.goOn(from: order, to: new, in: all, keeping: { all.keeping(Set(new)) }) == next)
        #expect(selected == MediaSelection(next), "\(item) to \(new)")
    }
    var kept = selection([3, 7], active: 7)
    #expect(kept.goOn(from: order, to: [10, 3, 1], in: all, keeping: { all.keeping([10, 3, 1]) }) == 1)
    #expect(kept == MediaSelection(3), "another selected one is left")
}

@Test func replacementsAreSelectedInsteadOfWhatIsGone() {
    var replaced = selection([3, 7], active: 7)
    replaced.follow(from: order, to: [10, 3, 70, 1], replacements: [7: 70, 3: 1])
    #expect(replaced == selection([3, 70], active: 70), "3 is still there")
    replaced.follow(from: [10, 3, 70, 1], to: [10, 3, 1], replacements: [70: 71])
    #expect(replaced == MediaSelection(3), "71 isn't in this view")
}

/// Few selected items are searched for in another way than many. Each is compared here
/// with the plain rules, for sizes on both sides of the limit between the two (32).
@Test func followingAnOrderGivesTheSameForFewAndManySelectedItems() throws {
    var random = SplitMix64(seed: 515)
    for round in 0..<3_000 {
        let all = Array(Int64(0)..<120).shuffled(using: &random)
        let old = Array(all.prefix(Int.random(in: 60...120, using: &random)))
        let new = Array(all.shuffled(using: &random).prefix(Int.random(in: 0...120, using: &random)))
        let size = Int.random(in: 1...(round.isMultiple(of: 2) ? 4 : 70), using: &random)
        // Some aren't in the old order either.
        let ids = Set(all.shuffled(using: &random).prefix(size))
        let active = try #require(ids.randomElement(using: &random))
        let replacements = Dictionary(uniqueKeysWithValues: zip(
            all.shuffled(using: &random).prefix(Int.random(in: 0...50, using: &random)),
            all.shuffled(using: &random)
        ))

        let gone = ids.filter { !new.contains($0) }
        func replacement(of id: Int64) -> Int64? {
            replacements[id].flatMap { new.contains($0) ? $0 : nil }
        }
        let expected = ids.subtracting(gone).union(gone.compactMap(replacement))
        var expectedActive: Int64? = active
        if gone.contains(active) {
            let index = old.firstIndex(of: active)
            expectedActive = replacement(of: active)
                ?? index.flatMap { old[$0...].first(where: expected.contains) }
                ?? index.flatMap { old[..<$0].last(where: expected.contains) }
                ?? new.first(where: expected.contains)
        }

        var followed = selection(ids, active: active)
        let returned = followed.follow(from: old, to: new, replacements: replacements)
        try #require(returned == gone, "round \(round)")
        try #require(followed.itemIDs == expected, "round \(round)")
        try #require(followed.activeID == expectedActive, "round \(round)")

        // Taking the active one out goes to the nearest one left in the same way.
        let left = ids.subtracting([active])
        let index = old.firstIndex(of: active)
        let nearest = index.flatMap { old[$0...].first(where: left.contains) }
            ?? index.flatMap { old[..<$0].last(where: left.contains) }
        var toggled = selection(ids, active: active)
        toggled.toggle(active, in: old)
        try #require(toggled.itemIDs == left && toggled.activeID == nearest, "round \(round)")
        var removed = selection(ids, active: active)
        removed.remove([active], in: old)
        try #require(removed.itemIDs == left && removed.activeID == nearest, "round \(round)")
    }
}

@Test func neighborsFollowTheOrderAndCanStayWithinTheSelection() {
    let several = selection([10, 7, 9], active: 7)
    let all = several.neighbors(in: order, withinSelection: false)
    #expect(all.next == 1 && all.previous == 3)
    let within = several.neighbors(in: order, withinSelection: true)
    #expect(within.next == 9 && within.previous == 10)
    let first = selection([10, 7], active: 10).neighbors(in: order, withinSelection: true)
    #expect(first.next == 7 && first.previous == nil)
    #expect(MediaSelection(99).neighbors(in: order, withinSelection: false) == (nil, nil))
}
