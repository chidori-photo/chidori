// Covers features/browsing/shuffle.feature: "Hierarchical shuffle balances
// every level of the folder tree".
import Testing
@testable import ChidoriDomain

/// Folders with their parent and number of own photos.
private typealias Folders = [(id: Int64, parent: Int64?, photos: Int)]

/// The folder of every photo in hierarchical order.
private func hierarchicalSchedule(
    _ folders: Folders,
    seed: UInt64,
    check: @escaping () -> Void = {}
) throws -> [Int64] {
    let tree = try ShuffleFolderTree(folders.map { .init(folderID: $0.id, parentID: $0.parent) })
    var items: [ShuffleItem] = []
    for folder in folders {
        for _ in 0..<folder.photos {
            items.append(ShuffleItem(id: Int64(items.count + 1), group: .folder(folder.id)))
        }
    }
    let input = try ShuffleInput(items, groupedBy: .folder, in: tree)
    let hierarchy = try #require(input.hierarchy)
    var random = SplitMix64(seed: seed)
    var cancellation = CancellationCheck(check)
    var rounds = BranchRounds(groupSizes: input.groupSizes, hierarchy: hierarchy)
    return try rounds.schedule(random: &random, cancellation: &cancellation).map {
        tree.folderIDs[hierarchy.folderOfGroup[Int($0)]]
    }
}

/// Checks each level on its own: of the photos below a folder, those of its
/// branches must come in rounds. The folder itself stands for its own photos.
private func everyLevelIsInRounds(_ schedule: [Int64], _ folders: Folders) -> Bool {
    let parents = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.parent) })
    // For each folder, the branch of every photo below it, in order.
    var branches: [Int64: [Int]] = [:]
    for folder in schedule {
        branches[folder, default: []].append(Int(folder))
        var child = folder
        while let parent = parents[child] ?? nil {
            branches[parent, default: []].append(Int(child))
            child = parent
        }
    }
    return branches.values.allSatisfy(isInRounds)
}

@Test func wildlifeAndLandscapesTakeTurns() throws {
    // 1 = open folder, 2 = Wildlife with 6 subfolders, 3 = Landscapes with one.
    var folders: Folders = [(1, nil, 0), (2, 1, 0), (3, 1, 0), (30, 3, 40)]
    folders += (20..<26).map { (id: $0, parent: 2, photos: 10) }
    let schedule = try hierarchicalSchedule(folders, seed: 1)
    #expect(schedule.count == 100)

    // Landscapes has 40 photos, so the first 80 are 40 pairs of one each.
    for pair in 0..<40 {
        #expect(schedule[pair * 2..<pair * 2 + 2].count { $0 == 30 } == 1)
    }
    #expect(!schedule[80...].contains(30))
    // The subfolders of Wildlife take turns among themselves.
    #expect(isInRounds(schedule.filter { $0 != 30 }.map(Int.init)))
    #expect(everyLevelIsInRounds(schedule, folders))
}

@Test func aFoldersOwnPhotosCountAsOneMoreBranch() throws {
    // Folder 4 is empty, and 5 has only an empty subfolder. Neither may take a
    // turn, or a round would have fewer than 3 photos.
    let folders: Folders = [
        (1, nil, 20), (2, 1, 20), (3, 1, 20), (4, 1, 0), (5, 1, 0), (6, 5, 0),
    ]
    let schedule = try hierarchicalSchedule(folders, seed: 2)
    for round in 0..<20 {
        #expect(schedule[round * 3..<round * 3 + 3].sorted() == [1, 2, 3])
    }
}

@Test func everyLevelOfAGeneratedTreeIsBalanced() throws {
    var random = SplitMix64(seed: 77)
    for seed in UInt64(0)..<30 {
        var folders: Folders = [(1, nil, Int(random.number(below: 5)))]
        for id in Int64(2)...40 {
            // Any earlier folder can be the parent; about every third is empty.
            let parent = Int64(random.number(below: UInt64(id - 1))) + 1
            let photos = random.number(below: 3) == 0 ? 0 : Int(random.number(below: 30))
            folders.append((id, parent, photos))
        }
        let schedule = try hierarchicalSchedule(folders, seed: seed)
        for folder in folders {
            #expect(schedule.count { $0 == folder.id } == folder.photos)
        }
        #expect(everyLevelIsInRounds(schedule, folders))
    }
}

@Test func everyPlaceInARoundIsOpenToEverySubfolder() throws {
    // Folder 2 has three subfolders with 3 photos each. Counts how often each
    // subfolder is at each place of their own rounds, for the first and the last.
    let folders: Folders = [(1, nil, 0), (2, 1, 0), (3, 1, 9), (4, 2, 3), (5, 2, 3), (6, 2, 3)]
    var counts = Array(repeating: [0, 0, 0], count: 3)
    for seed in UInt64(0)..<2_000 {
        let schedule = try hierarchicalSchedule(folders, seed: seed).filter { $0 != 3 }
        for round in [0, 2] {
            for place in 0..<3 {
                counts[place][Int(schedule[round * 3 + place]) - 4] += 1
            }
        }
    }
    for count in counts.joined() {
        // 1,333 expected, with a standard deviation of 30.
        #expect(abs(count - 1_333) < 150, "\(counts)")
    }
}

@Test func aTreeWithOneLevelIsAStratifiedShuffle() throws {
    let sizes = [30, 4, 12]
    let folders: Folders = [(1, nil, 0), (2, 1, 30), (3, 1, 4), (4, 1, 12)]
    let schedule = try hierarchicalSchedule(folders, seed: 9)
    #expect(try schedule.map { Int($0) - 2 } == stratifiedSchedule(sizes: sizes, seed: 9))
}

@Test func deepAndWideTreesAreFast() throws {
    // A chain of 20,000 folders inside each other, with a photo in each and 1,000
    // in the last. Going down the whole chain for each photo would take at least
    // 20 million steps.
    final class Counter { var calls = 0 }
    let counter = Counter()
    let depth = Int64(20_000)
    let chain: Folders = (1...depth).map {
        ($0, $0 == 1 ? nil : $0 - 1, $0 == depth ? 1_000 : 1)
    }
    let deep = try hierarchicalSchedule(chain, seed: 4) { counter.calls += 1 }
    #expect(deep.count == 20_999)
    #expect(counter.calls * CancellationCheck.interval < 500_000)

    let wide: Folders = [(1, nil, 0)] + (2...20_000).map { ($0, 1, 1) }
    let schedule = try hierarchicalSchedule(wide, seed: 4)
    #expect(Set(schedule).count == 19_999)
}

@Test func anEmptyTreeGivesAnEmptyOrder() throws {
    #expect(try hierarchicalSchedule([(1, nil, 0), (2, 1, 0)], seed: 1).isEmpty)
}
