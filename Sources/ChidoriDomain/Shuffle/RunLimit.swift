/// Limits how many items of one group come in a row, without giving up more of
/// the strategy's order than needed.
///
/// It isn't enough to put another group in between whenever a run gets too long.
/// With 800 and 200 items that uses up the small group early, and hundreds of
/// the large one remain in a row at the end. So each step also looks at what is
/// left.
enum RunLimit {
    /// Rearranges a schedule. Every group keeps its number of places.
    ///
    /// Each step takes the first group in the schedule that may continue, with one
    /// exception. Say that `largest` items are left in the largest group and
    /// `others` in all others together. They leave `others + 1` gaps for the
    /// largest: one before each and one after the last.
    ///
    /// - **The limit can still be held** if `largest` fits into the gaps, at most
    ///   `limit` in each. Taking an item of another group uses up a gap. If the
    ///   largest group needs that one too, it goes first. So a limit that can be
    ///   held at the start is held to the end.
    /// - **It can't be held** if there are more. Then the strategy's balance is
    ///   worth more than the limit. The largest group never goes first, and runs
    ///   may be as long as if it were spread evenly over the gaps.
    ///
    /// Only one group can be too large for its gaps, because it has over half of
    /// all items. Time and memory are proportional to the numbers of items and
    /// groups.
    static func apply(
        _ runLimit: ShuffleRunLimit,
        to schedule: [Int32],
        groupSizes: [Int],
        cancellation: inout CancellationCheck
    ) throws -> [Int32] {
        // No run is longer than the schedule. A larger limit makes no difference,
        // but could overflow the multiplications below.
        let limit = min(runLimit.value, schedule.count)

        var groups = GroupsBySize(groupSizes)
        var left = schedule.count
        var result: [Int32] = []
        result.reserveCapacity(schedule.count)

        /// The next place of the schedule to look at.
        var next = 0
        /// For each group, how many of its places from `next` on are used up
        /// already, because it had to go first.
        var usedAhead = Array(repeating: Int32(0), count: groupSizes.count)
        /// Places before `next` that had to wait. They are always of one group:
        /// `next` moves past a waiting group only while that group is at the
        /// limit, and as soon as it isn't, it is the first that may continue.
        var waiting = (group: Int32(-1), count: 0)
        /// The group at the end of the result, and how many of it are in a row.
        var run = (group: Int32(-1), length: 0)

        while left > 0 {
            try cancellation.step()
            let group: Int32
            let largest = groups.largest
            let largestSize = groups.sizes[Int(largest)]
            let others = left - largestSize
            let canBeHeld = largestSize <= limit * (others + 1)
            // Adding `others` rounds the division up.
            let longestRun = canBeHeld ? limit : (largestSize + others) / (others + 1)
            let blocked = run.length >= longestRun ? run.group : nil
            let mustGoFirst = canBeHeld && largestSize > limit * others && largest != blocked

            if others == 0 || mustGoFirst {
                group = largest
                if waiting.count > 0, waiting.group == group {
                    waiting.count -= 1
                } else {
                    usedAhead[Int(group)] += 1
                }
            } else {
                if waiting.count > 0, waiting.group != blocked {
                    group = waiting.group
                    waiting.count -= 1
                } else {
                    // This ends, because `others` isn't 0: at least two groups
                    // have items left, and only one is blocked.
                    while true {
                        try cancellation.step()
                        let candidate = schedule[next]
                        next += 1
                        if usedAhead[Int(candidate)] > 0 {
                            usedAhead[Int(candidate)] -= 1
                        } else if candidate == blocked {
                            waiting = (candidate, waiting.count + 1)
                        } else {
                            group = candidate
                            break
                        }
                    }
                }
            }
            result.append(group)
            groups.takeOne(from: group)
            left -= 1
            run = run.group == group ? (group, run.length + 1) : (group, 1)
        }
        return result
    }
}

/// Knows the largest group while groups shrink one item at a time, in a constant
/// number of steps per item.
private struct GroupsBySize {
    private(set) var sizes: [Int]
    /// All groups, largest first.
    private var ranking: [Int32]
    /// Where each group is in `ranking`.
    private var ranks: [Int32]
    /// For each size, how many groups have at least that size. So the last group
    /// of size `s` in the ranking is at `countAtLeast[s] - 1`.
    private var countAtLeast: [Int32]

    init(_ sizes: [Int]) {
        self.sizes = sizes
        ranking = sizes.indices.sorted { sizes[$0] > sizes[$1] }.map(Int32.init)
        ranks = Array(repeating: 0, count: sizes.count)
        for (rank, group) in ranking.enumerated() {
            ranks[Int(group)] = Int32(rank)
        }
        countAtLeast = Array(repeating: 0, count: (sizes.max() ?? 0) + 1)
        for size in sizes {
            countAtLeast[size] += 1
        }
        for size in countAtLeast.indices.dropLast().reversed() {
            countAtLeast[size] += countAtLeast[size + 1]
        }
    }

    var largest: Int32 { ranking[0] }

    /// Moves the group behind all others of its size, where it can shrink without
    /// breaking the ranking.
    mutating func takeOne(from group: Int32) {
        let size = sizes[Int(group)]
        let rank = Int(ranks[Int(group)])
        let lastRank = Int(countAtLeast[size]) - 1
        let other = ranking[lastRank]
        ranking.swapAt(rank, lastRank)
        ranks[Int(other)] = Int32(rank)
        ranks[Int(group)] = Int32(lastRank)
        countAtLeast[size] -= 1
        sizes[Int(group)] = size - 1
    }
}
