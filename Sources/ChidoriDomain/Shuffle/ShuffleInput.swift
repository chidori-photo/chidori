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
    /// Sorted by group key, then by ID.
    let itemIDs: [Int64]
    /// Group `g` has the items at `groupStarts[g]..<groupStarts[g + 1]`, and
    /// at least one.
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
    /// - Throws: `ShuffleError.repeatedItem`, also for an item in both lists.
    public init(
        ungrouped itemIDs: [Int64],
        missingItemIDs: [Int64] = [],
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        // One group with everything.
        let items = itemIDs.map { ShuffleItem(id: $0, group: .withoutValue) }
        let (sorted, starts) = try Self.sortedByGroup(items, missingItemIDs)
        grouping = nil
        self.itemIDs = sorted.map(\.id)
        groupStarts = starts
        self.missingItemIDs = missingItemIDs.sorted()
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
    /// - Throws: `ShuffleError.repeatedItem` or, for `.folder` with a tree,
    ///   `.itemInUnknownFolder`.
    public init(
        _ items: [ShuffleItem],
        groupedBy grouping: ShuffleGrouping,
        in tree: ShuffleFolderTree? = nil,
        missingItemIDs: [Int64] = [],
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        let (sorted, starts) = try Self.sortedByGroup(items, missingItemIDs)
        self.grouping = grouping
        itemIDs = sorted.map(\.id)
        groupStarts = starts
        self.missingItemIDs = missingItemIDs.sorted()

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

    private static func sortedByGroup(
        _ items: [ShuffleItem],
        _ missingItemIDs: [Int64]
    ) throws(ShuffleError) -> (items: [ShuffleItem], starts: [Int]) {
        // Sorted by ID alone, a repeated ID is next to itself, even if the two
        // are in different groups.
        let allIDs = (items.map(\.id) + missingItemIDs).sorted()
        for (id, next) in zip(allIDs, allIDs.dropFirst()) where id == next {
            throw .repeatedItem(id)
        }
        // Swift compares tuples from left to right.
        let items = items.sorted { ($0.group, $0.id) < ($1.group, $1.id) }
        var starts: [Int] = []
        for index in items.indices where index == 0 || items[index].group != items[index - 1].group {
            starts.append(index)
        }
        starts.append(items.count)
        return (items, starts)
    }
}
