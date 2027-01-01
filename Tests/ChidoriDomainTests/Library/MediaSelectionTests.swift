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

@Test func removingTheActiveItemOutsideTheOrderLeavesAnActiveOne() {
    var toggled = selection([3, 7, 4], active: 7)
    toggled.toggle(7, in: [10, 3, 4])
    #expect(toggled.itemIDs == [3, 4] && toggled.activeID == 3)

    var removed = selection([3, 7, 4], active: 7)
    removed.remove([7], in: [10])
    #expect(removed.itemIDs == [3, 4] && removed.activeID == 3)

    var outside = selection([7, 4], active: 7)
    outside.toggle(7, in: [10])
    #expect(outside.itemIDs == [4] && outside.activeID == 4)

    var empty = selection([7], active: 7)
    empty.toggle(7, in: [10])
    #expect(empty == MediaSelection())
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

/// Another order that the user chose begins a new range, even if its photos are still together.
@Test func anEndedRangeStaysSelectedWhenTheNextOneBegins() {
    var range = MediaSelection(7)
    range.extend(to: 9, in: order)
    range.endRange()
    range.extend(to: 3, in: [7, 3, 4, 1, 9, 10])
    #expect(range.itemIDs == [7, 1, 9, 3])
}

/// From 3 to 9, so 3, 7, 1 and 9 are selected.
private func range(backward: Bool = false) -> MediaSelection {
    var range = MediaSelection(backward ? 9 : 3)
    range.extend(to: backward ? 3 : 9, in: order)
    return range
}

/// In another order, other items are between the ends of the range.
@Test(arguments: [
    [7, 3, 4, 1, 9, 10], // Shuffled.
    [10, 9, 1, 7, 3, 4], // The other way round.
    [10, 3, 7, 11, 1, 9, 4], // A new one in the middle.
    [10, 3, 7, 4, 1, 9], // One from outside.
    [7, 10, 3, 1, 9, 4], // One left the middle.
    [10, 3, 7, 1, 4, 9], // Only the end moved away.
] as [[Int64]], [false, true])
func aRangeStaysSelectedWhenTheOrderChangesAndTheNextOneBegins(new: [Int64], backward: Bool) {
    for target in new {
        var range = range(backward: backward)
        range.follow(from: order, to: new)
        #expect(range.itemIDs == [3, 7, 1, 9])
        range.extend(to: target, in: new)
        var next = MediaSelection([3, 7, 1, 9], activeID: backward ? 9 : 3)
        next.extend(to: target, in: new)
        #expect(range.itemIDs == next.itemIDs, "to \(target)")
    }
}

/// Then the first photo of the range is still active, and it can get shorter.
@Test(arguments: [
    ([10, 3, 7, 1, 9, 4, 11, 12], [3, 7]), // New ones at the end.
    ([11, 10, 12, 3, 7, 1, 9, 13, 4], [3, 7]), // New ones around it.
    ([4, 3, 7, 1, 9, 10], [3, 7]), // Others moved around it.
    ([3, 7, 1, 9], [3, 7]), // The others are gone.
    ([10, 3, 7, 9, 4], [3, 7]), // One in the middle is gone.
    ([10, 3, 7, 1, 4], [3, 7]), // The one at the end is gone.
    ([10, 3, 7, 4, 11], [3, 7]), // The last two are gone.
] as [([Int64], Set<Int64>)])
func aRangeGoesOnWhileItsItemsStayTogether(new: [Int64], shorter: Set<Int64>) {
    var range = range()
    range.follow(from: order, to: new)
    range.extend(to: 7, in: new)
    #expect(range.itemIDs == shorter)
    #expect(range.activeID == 3)
}

@Test func aRangeWithAReplacedItemGoesOnOnlyIfThatIsInItsPlace() {
    for (new, expected) in [
        ([10, 3, 70, 1, 9, 4], [3, 70]), // Kept its name.
        ([10, 3, 1, 9, 4, 70], [3, 1, 9, 70]), // At the end of a random order.
    ] as [([Int64], Set<Int64>)] {
        var range = range()
        range.follow(from: order, to: new, replacements: [7: 70])
        range.extend(to: new[2], in: new)
        #expect(range.itemIDs == expected)
    }
    var end = range()
    end.follow(from: order, to: [10, 3, 7, 1, 90, 4], replacements: [9: 90])
    end.extend(to: 7, in: [10, 3, 7, 1, 90, 4])
    #expect(end.itemIDs == [3, 7])
}

/// An item that stands for another photo now leaves the selection, but not the range.
@Test func aRangeGoesOnAroundAnItemThatWasDeselected() {
    for new in [[10, 3, 7, 1, 9, 4], [10, 3, 1, 9, 4], [10, 3, 1, 9, 4, 7]] as [[Int64]] {
        var range = range()
        range.remove([7], in: order)
        range.follow(from: order, to: new)
        range.extend(to: 1, in: new)
        #expect(!range.contains(9), "\(new)")
    }
}

/// Whatever happens to the order, a range takes away only what is beside the active item, and
/// adds only what is in the new range. Compared with a model that keeps the range as a list.
@Test func aRangeOnlyChangesWhatIsSeenBesideTheActiveItem() throws {
    var random = SplitMix64(seed: 927)
    var (kept, ended) = (0, 0)
    for round in 0..<2_000 {
        var shown = Array(Int64(0)..<20).shuffled(using: &random)
        var nextID: Int64 = 100
        let active = try #require(shown.randomElement(using: &random))
        var selection = MediaSelection(active)
        var expected: Set<Int64> = [active]
        // Begins with the active item.
        var model = [active]
        var isForward = true

        func items(from start: Int64, to end: Int64) throws -> [Int64] {
            let from = try #require(shown.firstIndex(of: start))
            let to = try #require(shown.firstIndex(of: end))
            return from <= to ? Array(shown[from...to]) : shown[to...from].reversed()
        }
        for _ in 0..<8 {
            let old = shown
            switch Int.random(in: 0..<6, using: &random) {
            case 0:
                shown.append(nextID)
                nextID += 1
            case 1:
                shown.insert(nextID, at: Int.random(in: 0...shown.count, using: &random))
                nextID += 1
            case 2:
                let gone = Set(shown.shuffled(using: &random).prefix(3)).subtracting([active])
                shown.removeAll(where: gone.contains)
            case 3:
                let moved = shown.remove(at: Int.random(in: 0..<shown.count, using: &random))
                shown.insert(moved, at: Int.random(in: 0...shown.count, using: &random))
            case 4 where Int.random(in: 0..<3, using: &random) == 0:
                shown.shuffle(using: &random)
            default:
                break
            }
            selection.follow(from: old, to: shown)
            expected.formIntersection(shown)
            model.removeAll { !shown.contains($0) }
            let start = try #require(shown.firstIndex(of: active))
            let beside = isForward ? Array(shown[start...]) : shown[...start].reversed()
            if beside.starts(with: model) {
                kept += model.count > 1 ? 1 : 0
            } else {
                ended += 1
                model = [active]
            }
            try #require(selection.itemIDs == expected, "round \(round)")

            let target = try #require(shown.randomElement(using: &random))
            selection.extend(to: target, in: shown)
            let new = try items(from: active, to: target)
            isForward = new.last == shown[start...].first { $0 == target }
            expected = expected.subtracting(model).union(new)
            model = new
            try #require(selection.itemIDs == expected, "round \(round)")
            try #require(selection.activeID == active)
        }
    }
    #expect(kept > 1_000 && ended > 1_000)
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
@Test func anItemIsSelectedInsteadOfAnotherOneThatStays() {
    var replaced = selection([3, 7], active: 7)
    replaced.replace(7, with: 1)
    #expect(replaced == selection([3, 1], active: 1))
    replaced.replace(3, with: 9)
    #expect(replaced == selection([9, 1], active: 1))
    replaced.replace(3, with: 7)
    #expect(replaced == selection([9, 1], active: 1), "3 isn't selected")
    // The next range starts anew.
    replaced = MediaSelection(10)
    replaced.extend(to: 3, in: order)
    replaced.replace(3, with: 9)
    #expect(replaced.rangeEndID == nil)
}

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

        // Taking the active one out goes to the nearest one left in the same way. If the
        // order doesn't hold it, the first selected one in the order follows, or else any.
        let left = ids.subtracting([active])
        let index = old.firstIndex(of: active)
        let nearest: Int64?
        if let index {
            nearest = old[index...].first(where: left.contains)
                ?? old[..<index].last(where: left.contains)
                ?? left.min()
        } else {
            nearest = old.first(where: left.contains) ?? left.min()
        }
        var toggled = selection(ids, active: active)
        toggled.toggle(active, in: old)
        try #require(toggled.itemIDs == left && toggled.activeID == nearest, "round \(round)")
        var removed = selection(ids, active: active)
        removed.remove([active], in: old)
        try #require(removed.itemIDs == left && removed.activeID == nearest, "round \(round)")
    }
}

@Test func aRangeEndFollowsAReplacementOrTheLastOneLeft() {
    var replaced = MediaSelection(3)
    replaced.extend(to: 9, in: order)
    replaced.follow(from: order, to: [10, 3, 7, 1, 90, 4], replacements: [9: 90])
    #expect(replaced.itemIDs == [3, 7, 1, 90])
    #expect(replaced.rangeEndID == 90)

    var shorter = MediaSelection(3)
    shorter.extend(to: 9, in: order)
    shorter.follow(from: order, to: [10, 3, 7, 1, 4])
    #expect(shorter.itemIDs == [3, 7, 1])
    #expect(shorter.rangeEndID == 1)
}

@Test func removingTheRangeEndStartsTheNextRangeAnew() {
    var range = MediaSelection(3)
    range.extend(to: 9, in: order)
    range.remove([7], in: order)
    #expect(range.rangeEndID == 9)
    range.remove([9], in: order)
    #expect(range.rangeEndID == nil)
    #expect(range.itemIDs == [3, 1])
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

@Test func theNeighborsOfAPlaceArePlacesToo() {
    let several = MediaSelection([10, 30, 50], activeID: 30)
    let order: [Int64] = [10, 20, 30, 40, 50]
    #expect(several.neighborIndices(of: 2, in: order, withinSelection: false) == (3, 1))
    #expect(several.neighborIndices(of: 2, in: order, withinSelection: true) == (4, 0))
    #expect(several.neighborIndices(of: 0, in: order, withinSelection: true) == (2, nil))
    #expect(several.neighborIndices(of: 4, in: order, withinSelection: false) == (nil, 3))
}
