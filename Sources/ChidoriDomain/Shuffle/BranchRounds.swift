/// The rounds of the stratified and the hierarchical shuffle.
///
/// A round takes one item from each branch, in a new random order every round.
/// Branches without items left don't take part in the next one. A branch is
/// either a group or a folder with branches of its own; when it is a folder's
/// turn, the folder takes the item from the next branch of its own round. So
/// each level is balanced the same way, however many items are below it.
///
/// The stratified shuffle is the simplest case: one folder with all groups.
///
/// Strategies only decide which group is next, as a list of group numbers (a
/// *schedule*). The items inside a group are shuffled separately.
struct BranchRounds {
    /// A folder's branches are at `start..<start + count` in `branches`.
    private struct Folder {
        let start: Int
        /// Branches in the current round.
        var count = 0
        /// How many of them had their turn.
        var taken = 0
        /// How many of those have items left. They are moved to the front.
        var kept = 0
    }

    /// A branch is a number: groups are `0..<groupCount`, and folders follow.
    /// `Int32` takes half the memory of `Int`, and its limit of 2 billion is far
    /// beyond any library.
    private var branches: [Int32]
    private var folders: [Folder]
    /// Items left below each branch.
    private var remaining: [Int32]
    private let groupCount: Int
    private let root: Int

    /// Rounds over all groups, for the stratified shuffle.
    init(groupSizes: [Int]) {
        self.init(
            groupSizes: groupSizes,
            folderOfGroup: Array(repeating: 0, count: groupSizes.count),
            parents: [nil],
            topDown: [0]
        )
    }

    /// Rounds at every level of a folder tree. A folder's branches are its own
    /// items, if it has any, and the subfolders with any items below them.
    init(groupSizes: [Int], hierarchy: ShuffleInput.Hierarchy) {
        self.init(
            groupSizes: groupSizes,
            folderOfGroup: hierarchy.folderOfGroup,
            parents: hierarchy.tree.parents,
            topDown: hierarchy.tree.topDown
        )
    }

    private init(groupSizes: [Int], folderOfGroup: [Int], parents: [Int?], topDown: [Int]) {
        groupCount = groupSizes.count
        root = groupCount + topDown[0]

        // Count the items below each folder from the bottom up, so that every
        // folder is complete before it is added to its parent.
        remaining = groupSizes.map(Int32.init) + Array(repeating: 0, count: parents.count)
        for (group, folder) in folderOfGroup.enumerated() {
            remaining[groupCount + folder] += remaining[group]
        }
        for folder in topDown.reversed() {
            guard let parent = parents[folder] else { continue }
            remaining[groupCount + parent] += remaining[groupCount + folder]
        }

        // The folder that holds a branch, or nil if the branch takes no part.
        let remaining = remaining, groupCount = groupCount
        func holder(of branch: Int) -> Int? {
            guard remaining[branch] > 0 else { return nil }
            return branch < groupCount ? folderOfGroup[branch] : parents[branch - groupCount]
        }

        // One array for the branches of all folders: count them, give each folder
        // its part of the array, then fill the parts.
        var counts = Array(repeating: 0, count: parents.count)
        for branch in remaining.indices {
            if let folder = holder(of: branch) { counts[folder] += 1 }
        }
        folders = []
        folders.reserveCapacity(counts.count)
        var start = 0
        for count in counts {
            folders.append(Folder(start: start))
            start += count
        }
        branches = Array(repeating: 0, count: start)
        for branch in remaining.indices {
            guard let folder = holder(of: branch) else { continue }
            branches[folders[folder].start + folders[folder].count] = Int32(branch)
            folders[folder].count += 1
        }
    }

    /// The group of every place in the order.
    mutating func schedule(
        random: inout SplitMix64,
        cancellation: inout CancellationCheck
    ) throws -> [Int32] {
        let itemCount = Int(remaining[root])
        var schedule: [Int32] = []
        schedule.reserveCapacity(itemCount)
        for _ in 0..<itemCount {
            // Go down from the open folder until the branch is a group.
            var branch = root
            repeat {
                try cancellation.step()
                branch = try takeTurn(
                    in: branch - groupCount, random: &random, cancellation: &cancellation)
            } while branch >= groupCount
            schedule.append(Int32(branch))
        }
        return schedule
    }

    /// Takes one item from the next branch of a folder's round.
    /// - Returns: That branch.
    private mutating func takeTurn(
        in folder: Int,
        random: inout SplitMix64,
        cancellation: inout CancellationCheck
    ) throws -> Int {
        let start = folders[folder].start
        if folders[folder].taken == 0 {
            try random.shuffle(
                &branches, in: start..<start + folders[folder].count, cancellation: &cancellation)
        }

        let branch = skippingSingleBranches(Int(branches[start + folders[folder].taken]))
        folders[folder].taken += 1
        remaining[branch] -= 1
        if remaining[branch] > 0 {
            branches[start + folders[folder].kept] = Int32(branch)
            folders[folder].kept += 1
        }

        if folders[folder].taken == folders[folder].count {
            folders[folder].count = folders[folder].kept
            folders[folder].taken = 0
            folders[folder].kept = 0
        }
        return branch
    }

    /// A folder with a single branch has nothing to balance, so the branch can
    /// take its place for good. In a chain of folders inside folders, going down
    /// all of them for every item would take very long.
    private func skippingSingleBranches(_ branch: Int) -> Int {
        var branch = branch
        while branch >= groupCount, folders[branch - groupCount].count == 1 {
            branch = Int(branches[folders[branch - groupCount].start])
        }
        return branch
    }
}
