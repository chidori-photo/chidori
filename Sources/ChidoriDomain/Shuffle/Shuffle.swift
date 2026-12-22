/// Shuffles photos: the same input, configuration and seed always give the same
/// order.
///
/// An `enum` without cases can't be created. It only gives the functions a name
/// to live under, like `FolderSort`.
public enum Shuffle {
    /// The IDs of all items in shuffled order, each exactly once. Missing items
    /// follow after all others, shuffled among themselves.
    ///
    /// A grouped shuffle has two independent parts. First the items inside each
    /// group are shuffled. Then the strategy decides which group is next at every
    /// place, and each place takes the next item of its group. So no strategy and
    /// no limit on runs can lose or repeat an item.
    ///
    /// - Parameters:
    ///   - input: The items, made with the grouping that `configuration.grouping`
    ///     names, and for a hierarchical shuffle also with the folder tree.
    ///   - checkCancellation: Called every few thousand steps. If it throws, the
    ///     shuffle stops and passes the error on. From a task, pass
    ///     `Task.checkCancellation`.
    /// - Throws: `ShuffleError.groupingMismatch` or `.missingFolderTree`, or what
    ///   `checkCancellation` throws.
    public static func order(
        of input: ShuffleInput,
        by configuration: ShuffleConfiguration,
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> [Int64] {
        guard input.grouping == configuration.grouping else {
            throw ShuffleError.groupingMismatch(
                input: input.grouping, configuration: configuration.grouping)
        }
        var cancellation = CancellationCheck(checkCancellation)
        var random = seed.generator
        let groupSizes = input.groupSizes
        let order: [Int64]

        // `_` skips the grouping: the groups themselves are in the input.
        switch configuration {
        case .uniform:
            var itemIDs = input.itemIDs
            try random.shuffle(&itemIDs, in: itemIDs.indices, cancellation: &cancellation)
            order = itemIDs

        case let .stratified(_, runLimit):
            order = try balancedOrder(of: input, runLimit, &random, &cancellation) {
                var rounds = BranchRounds(groupSizes: groupSizes)
                return try rounds.schedule(random: &$0, cancellation: &$1)
            }

        case let .weighted(_, strength, runLimit):
            order = try balancedOrder(of: input, runLimit, &random, &cancellation) {
                try WeightedSchedule.make(
                    groupSizes: groupSizes, strength: strength, random: &$0, cancellation: &$1)
            }

        case let .distributed(_, runLimit):
            order = try balancedOrder(of: input, runLimit, &random, &cancellation) {
                try DistributedSchedule.make(
                    groupSizes: groupSizes, random: &$0, cancellation: &$1)
            }

        case let .hierarchical(runLimit):
            guard let hierarchy = input.hierarchy else { throw ShuffleError.missingFolderTree }
            order = try balancedOrder(of: input, runLimit, &random, &cancellation) {
                var rounds = BranchRounds(groupSizes: groupSizes, hierarchy: hierarchy)
                return try rounds.schedule(random: &$0, cancellation: &$1)
            }
        }

        // With random numbers of their own, so the number of missing items makes
        // no difference to the others.
        var missing = input.missingItemIDs
        var missingRandom = seed.generator(for: .missingItems)
        try missingRandom.shuffle(&missing, in: missing.indices, cancellation: &cancellation)
        return order + missing
    }

    /// Shuffles the items inside each group, and deals them out in the order of
    /// groups that `makeSchedule` returns.
    ///
    /// The closure gets the random numbers and the cancellation check passed in,
    /// because Swift doesn't let it change variables that this function is
    /// changing at the same time.
    private static func balancedOrder(
        of input: ShuffleInput,
        _ runLimit: ShuffleRunLimit?,
        _ random: inout SplitMix64,
        _ cancellation: inout CancellationCheck,
        makeSchedule: (inout SplitMix64, inout CancellationCheck) throws -> [Int32]
    ) throws -> [Int64] {
        var itemIDs = input.itemIDs
        for (start, end) in zip(input.groupStarts, input.groupStarts.dropFirst()) {
            try random.shuffle(&itemIDs, in: start..<end, cancellation: &cancellation)
        }

        var schedule = try makeSchedule(&random, &cancellation)
        if let runLimit {
            schedule = try RunLimit.apply(
                runLimit, to: schedule, groupSizes: input.groupSizes, cancellation: &cancellation)
        }

        var next = input.groupStarts
        var order: [Int64] = []
        order.reserveCapacity(itemIDs.count)
        for group in schedule {
            try cancellation.step()
            order.append(itemIDs[next[Int(group)]])
            next[Int(group)] += 1
        }
        return order
    }
}
