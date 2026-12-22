/// One item of a population and the group it counts for.
public struct ShuffleItem: Hashable, Sendable {
    public let id: Int64
    public let group: ShuffleGroupKey

    public init(id: Int64, group: ShuffleGroupKey) {
        self.id = id
        self.group = group
    }
}

/// The population of a shuffle, sorted so that only the items and their groups
/// decide an order, not how the catalog happened to return them.
///
/// The items of each group are next to each other in one array of IDs. For a
/// million items that takes 8 MB, where one array or object per group or item
/// would take many times as much.
public struct ShuffleInput: Sendable {
    /// What the groups stand for; nil if there are none.
    let grouping: ShuffleGrouping?
    /// Sorted by group key, then by ID. Without groups, just by ID.
    let itemIDs: [Int64]
    /// Group `g` has the items at `groupStarts[g]..<groupStarts[g + 1]`, and
    /// at least one. There is always one more start than groups.
    let groupStarts: [Int]
    /// Items whose file is missing, sorted by ID.
    let missingItemIDs: [Int64]
    /// For a hierarchical shuffle: the tree, and each group's folder in it.
    let hierarchy: Hierarchy?

    struct Hierarchy: Sendable {
        let tree: ShuffleFolderTree
        let folderOfGroup: [Int]
    }

    /// The input of a uniform shuffle, which has no groups.
    ///
    /// - Parameters:
    ///   - itemIDs: The items to shuffle, in any order.
    ///   - missingItemIDs: Items whose file is missing. They have no picture to
    ///     show, so they follow at the end instead of taking a group's turns.
    ///   - checkCancellation: As for `Shuffle.order(of:by:seed:checkCancellation:)`.
    ///     Sorting often takes longer than the shuffle itself.
    /// - Throws: `ShuffleError.repeatedItem`, also for an item in both lists, or
    ///   what `checkCancellation` throws.
    public init(
        ungrouped itemIDs: [Int64],
        missingItemIDs: [Int64] = [],
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        var cancellation = CancellationCheck(checkCancellation)
        self.itemIDs = try cancellation.sorted(itemIDs)
        self.missingItemIDs = try cancellation.sorted(missingItemIDs)
        try Self.refuseRepeats(self.itemIDs, self.missingItemIDs, &cancellation)
        grouping = nil
        groupStarts = [0]
        hierarchy = nil
    }

    /// The input of all other strategies.
    ///
    /// - Parameters:
    ///   - items: The items to shuffle, in any order.
    ///   - grouping: What the items' groups stand for. A key is only a number, so
    ///     nothing can check that it was made for this grouping. But naming it here
    ///     lets `Shuffle.order` refuse a configuration with another one.
    ///   - tree: The open folder and all below it. Only a hierarchical shuffle
    ///     needs it, with `.folder` as the grouping; others ignore it.
    ///   - missingItemIDs: As above.
    ///   - checkCancellation: As above.
    /// - Throws: `ShuffleError.repeatedItem` or, for `.folder` with a tree,
    ///   `.itemInUnknownFolder`, or what `checkCancellation` throws.
    public init(
        _ items: [ShuffleItem],
        groupedBy grouping: ShuffleGrouping,
        in tree: ShuffleFolderTree? = nil,
        missingItemIDs: [Int64] = [],
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        var cancellation = CancellationCheck(checkCancellation)
        self.missingItemIDs = try cancellation.sorted(missingItemIDs)
        // First by ID alone, because an item can also be repeated in another group.
        let sortedByID = try items.sorted { first, second in
            try cancellation.step()
            return first.id < second.id
        }
        try Self.refuseRepeats(sortedByID.map(\.id), self.missingItemIDs, &cancellation)

        let sorted = try sortedByID.sorted { first, second in
            try cancellation.step()
            // Swift compares tuples from left to right.
            return (first.group, first.id) < (second.group, second.id)
        }
        var starts: [Int] = []
        for index in sorted.indices
        where index == 0 || sorted[index].group != sorted[index - 1].group {
            starts.append(index)
        }
        starts.append(sorted.count)
        self.grouping = grouping
        itemIDs = sorted.map(\.id)
        groupStarts = starts

        guard let tree, grouping == .folder else {
            hierarchy = nil
            return
        }
        var folderOfGroup: [Int] = []
        folderOfGroup.reserveCapacity(starts.count - 1)
        for start in starts.dropLast() {
            let item = sorted[start]
            guard let folder = tree.position(of: item.group.rawValue) else {
                throw ShuffleError.itemInUnknownFolder(itemID: item.id, folderID: item.group.rawValue)
            }
            folderOfGroup.append(folder)
        }
        hierarchy = Hierarchy(tree: tree, folderOfGroup: folderOfGroup)
    }

    /// How many items each group has.
    var groupSizes: [Int] {
        // Pairs each start with the next one.
        zip(groupStarts, groupStarts.dropFirst()).map { $1 - $0 }
    }

    /// Looks for an ID that is twice in one of two sorted lists, or in both.
    private static func refuseRepeats(
        _ itemIDs: [Int64],
        _ missingItemIDs: [Int64],
        _ cancellation: inout CancellationCheck
    ) throws {
        for list in [itemIDs, missingItemIDs] {
            for (id, next) in zip(list, list.dropFirst()) {
                try cancellation.step()
                if id == next { throw ShuffleError.repeatedItem(id) }
            }
        }
        // Walk through both at once: skip the items before each missing one.
        var position = 0
        for id in missingItemIDs {
            while position < itemIDs.count, itemIDs[position] < id {
                try cancellation.step()
                position += 1
            }
            if position < itemIDs.count, itemIDs[position] == id {
                throw ShuffleError.repeatedItem(id)
            }
        }
    }
}
