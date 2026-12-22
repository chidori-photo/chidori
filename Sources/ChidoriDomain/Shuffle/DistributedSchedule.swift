/// The distributed shuffle: spreads each group over the whole order.
enum DistributedSchedule {
    /// A place for one item of a group on a scale from 0 to 1.
    struct Mark {
        let position: Double
        let group: Int32
    }

    /// The group of every place in the order.
    static func make(
        groupSizes: [Int],
        random: inout SplitMix64,
        cancellation: inout CancellationCheck
    ) throws -> [Int32] {
        var marks = try marks(groupSizes: groupSizes, random: &random, cancellation: &cancellation)
        // `sort` passes on errors of its closure, so even sorting can be canceled.
        // Equal positions are so rare that it doesn't matter which group goes
        // first, but it must be the same one every time. Within a group they need
        // no rule, because a schedule doesn't say which item of the group it is.
        try marks.sort { first, second in
            try cancellation.step()
            return (first.position, first.group) < (second.position, second.group)
        }
        return marks.map(\.group)
    }

    /// Cuts the scale into one equal part for each item of a group, and puts the
    /// item at a random position in its part. Every item gets a random number of
    /// its own; with one per group, groups of the same size would take turns in
    /// the same order from start to end.
    static func marks(
        groupSizes: [Int],
        random: inout SplitMix64,
        cancellation: inout CancellationCheck
    ) throws -> [Mark] {
        var marks: [Mark] = []
        marks.reserveCapacity(groupSizes.reduce(0, +))
        for (group, size) in groupSizes.enumerated() {
            for part in 0..<size {
                try cancellation.step()
                let position = (Double(part) + random.fraction()) / Double(size)
                marks.append(Mark(position: position, group: Int32(group)))
            }
        }
        return marks
    }
}

extension SplitMix64 {
    /// A random number from 0 up to, but not including, 1: one of the 2^53
    /// evenly spaced ones that a `Double` can tell apart.
    mutating func fraction() -> Double {
        // `0x1p-53` is Swift's way to write 2^-53 exactly.
        Double(next() >> 11) * 0x1p-53
    }
}
