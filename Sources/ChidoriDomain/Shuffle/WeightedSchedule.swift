import Foundation

/// The weighted shuffle: picks a group with a chance that grows with the items
/// it has left, as much as the strength allows.
enum WeightedSchedule {
    /// The group of every place in the order.
    static func make(
        groupSizes: [Int],
        strength: ShuffleStrength,
        random: inout SplitMix64,
        cancellation: inout CancellationCheck
    ) throws -> [Int32] {
        var remaining = groupSizes
        var weights = WeightTree(groupSizes.map { weight(remaining: $0, strength: strength) })
        let itemCount = groupSizes.reduce(0, +)
        var schedule: [Int32] = []
        schedule.reserveCapacity(itemCount)
        for _ in 0..<itemCount {
            try cancellation.step()
            // The total is above 0, because some group has items left.
            let group = weights.index(at: random.number(below: weights.total))
            remaining[group] -= 1
            weights.lower(group, to: weight(remaining: remaining[group], strength: strength))
            schedule.append(Int32(group))
        }
        return schedule
    }

    /// `remaining ^ (1 - strength)` as a whole number, and 0 for a group that is
    /// used up.
    ///
    /// Sums of fractions would be slightly off after many changes, until a used
    /// up group could be picked. Whole numbers are always exact, so the weight is
    /// stored in units of 1/2^20, about a millionth. Both ends of the scale have
    /// no fractions: strength 0 is the exact number of items, and strength 1 the
    /// same weight for every group.
    ///
    /// The total can't overflow: no weight is above `remaining * 2^20`, so it
    /// would take 2^44 items, 17 trillion.
    static func weight(remaining: Int, strength: ShuffleStrength) -> UInt64 {
        // 0 to the power of 0 is 1, so strength 1 needs this check too.
        guard remaining > 0 else { return 0 }
        // At least 2^20, because 1 to any power is 1.
        return UInt64((pow(Double(remaining), 1 - strength.value) * 1_048_576).rounded())
    }
}

/// Weights with their running sums (a Fenwick tree): finding the group for a
/// random number and changing a weight both take a few steps, about log2 of the
/// number of groups, instead of adding up all of them.
struct WeightTree {
    /// Element `i`, counted from 1, has the sum of the weights that end at `i`.
    /// How many that is, is the lowest bit set in `i`: element 12 (binary 1100)
    /// has the sum of 4 weights, 9 to 12. Element 0 is unused.
    private var sums: [UInt64]
    private var weights: [UInt64]
    private(set) var total: UInt64

    init(_ weights: [UInt64]) {
        self.weights = weights
        total = weights.reduce(0, +)
        sums = [0] + weights
        for index in sums.indices.dropFirst() {
            // The next larger sum that includes this one.
            let parent = index + (index & -index)
            if parent < sums.count { sums[parent] += sums[index] }
        }
    }

    /// Lays all weights next to each other on a line and returns the one that
    /// covers `position`. A weight of 0 covers nothing, so it is never returned.
    ///
    /// - Parameter position: Below `total`.
    func index(at position: UInt64) -> Int {
        var position = position
        var index = 0
        // The largest power of two that is an element, then half of it, and so on:
        // skip each sum that ends at or before the position.
        var step = sums.count > 1 ? 1 << (Int.bitWidth - 1 - (sums.count - 1).leadingZeroBitCount) : 0
        while step > 0 {
            let next = index + step
            if next < sums.count, sums[next] <= position {
                index = next
                position -= sums[next]
            }
            step /= 2
        }
        // Element `index` is the last one before the position. Elements count
        // from 1 and weights from 0, so this is the number of the weight after it.
        return index
    }

    /// Lowers a weight. Weights never rise, because groups only lose items.
    mutating func lower(_ index: Int, to weight: UInt64) {
        let difference = weights[index] - weight
        weights[index] = weight
        total -= difference
        var element = index + 1
        while element < sums.count {
            sums[element] -= difference
            element += element & -element
        }
    }
}
