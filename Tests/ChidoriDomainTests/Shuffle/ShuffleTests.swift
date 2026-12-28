// Covers features/browsing/shuffle.feature: "Every strategy shows all photos in
// a repeatable order", for every strategy with and without a limit on runs.
import Testing
@testable import ChidoriDomain

// MARK: - Every strategy

/// Forced unwrapping (`!`) is fine for constants in tests: a mistake fails at
/// once and always.
private let configurations: [ShuffleConfiguration] = [
    .uniform,
    .stratified(by: .folder),
    .stratified(by: .folder, runLimit: ShuffleRunLimit(2)!),
    .weighted(by: .folder, strength: ShuffleStrength(0)!),
    .weighted(by: .folder, strength: ShuffleStrength(0.5)!),
    .weighted(by: .folder, strength: ShuffleStrength(1)!),
    .weighted(by: .folder, strength: ShuffleStrength(0.3)!, runLimit: ShuffleRunLimit(1)!),
    .distributed(by: .folder),
    .distributed(by: .folder, runLimit: ShuffleRunLimit(1)!),
    .hierarchical(),
    .hierarchical(runLimit: ShuffleRunLimit(3)!),
]

// MARK: - Every kind of population

/// Folders with their own photos, as every strategy accepts them.
private struct Population: CustomTestStringConvertible {
    let testDescription: String
    var links: [ShuffleFolderTree.Link] = []
    var items: [ShuffleItem] = []
    var missing: [Int64] = []

    init(_ name: String) {
        testDescription = name
    }

    mutating func addFolder(_ id: Int64, in parent: Int64?, photos: Int) {
        links.append(.init(folderID: id, parentID: parent))
        for _ in 0..<photos {
            // IDs with gaps, as in the catalog.
            items.append(ShuffleItem(id: Int64(items.count) * 3 + 1, group: .folder(id)))
        }
    }

    /// The kind of input that the configuration needs. All that have groups use
    /// `.folder`.
    func input(for configuration: ShuffleConfiguration) throws -> ShuffleInput {
        if configuration.grouping == nil {
            return try ShuffleInput(ungrouped: items.map(\.id), missingItemIDs: missing)
        }
        return try ShuffleInput(
            items, groupedBy: .folder, in: ShuffleFolderTree(links), missingItemIDs: missing)
    }

    var sortedIDs: [Int64] {
        (items.map(\.id) + missing).sorted()
    }
}

private func populations() -> [Population] {
    var empty = Population("empty")
    empty.addFolder(1, in: nil, photos: 0)

    var single = Population("a single photo")
    single.addFolder(1, in: nil, photos: 1)

    var oneGroup = Population("one group")
    oneGroup.addFolder(1, in: nil, photos: 300)

    var manyGroups = Population("10,000 groups of one")
    manyGroups.addFolder(1, in: nil, photos: 0)
    for id in Int64(2)...10_001 { manyGroups.addFolder(id, in: 1, photos: 1) }

    var skewed = Population("a huge group and many tiny ones")
    skewed.addFolder(1, in: nil, photos: 0)
    skewed.addFolder(2, in: 1, photos: 5_000)
    for id in Int64(3)...502 { skewed.addFolder(id, in: 1, photos: Int(id % 3)) }

    var deep = Population("a deep tree")
    for id in Int64(1)...3_000 {
        deep.addFolder(id, in: id == 1 ? nil : id - 1, photos: id.isMultiple(of: 3) ? 2 : 0)
    }

    var onlyMissing = Population("only missing photos")
    onlyMissing.addFolder(1, in: nil, photos: 0)
    onlyMissing.missing = Array(5_000...5_050)

    var all = [empty, single, oneGroup, manyGroups, skewed, deep, onlyMissing]
    var random = SplitMix64(seed: 2_026)
    for number in 1...12 {
        var generated = Population("generated tree \(number)")
        generated.addFolder(1, in: nil, photos: Int(random.number(below: 4)))
        for id in 2...Int64(random.number(below: 60) + 2) {
            generated.addFolder(
                id, in: Int64(random.number(below: UInt64(id - 1))) + 1,
                photos: max(0, Int(random.number(below: 30)) - 10))
        }
        generated.missing = (0..<Int64(random.number(below: 10))).map { 100_000 - $0 }
        all.append(generated)
    }
    return all
}

@Test(arguments: populations())
private func everyPhotoAppearsOnceInARepeatableOrder(population: Population) throws {
    let seed = ShuffleSeed(rawValue: 8)

    // The same photos and folders, listed in another order.
    var reordered = population
    var random = SplitMix64(seed: 1)
    var cancellation = CancellationCheck {}
    try random.shuffle(&reordered.items, in: reordered.items.indices, cancellation: &cancellation)
    try random.shuffle(&reordered.links, in: reordered.links.indices, cancellation: &cancellation)
    reordered.missing.reverse()

    // The same groups under other numbers. Only their order counts.
    var renumbered = population
    func number(_ id: Int64) -> Int64 { id * 7 + 1_000 }
    renumbered.items = population.items.map {
        ShuffleItem(id: $0.id, group: .folder(number($0.group.rawValue)))
    }
    renumbered.links = population.links.map {
        .init(folderID: number($0.folderID), parentID: $0.parentID.map(number))
    }

    for configuration in configurations {
        let input = try population.input(for: configuration)
        let reorderedInput = try reordered.input(for: configuration)
        let renumberedInput = try renumbered.input(for: configuration)
        let order = try Shuffle.order(of: input, by: configuration, seed: seed)
        #expect(order.sorted() == population.sortedIDs, "\(configuration)")
        #expect(try Shuffle.order(of: input, by: configuration, seed: seed) == order)
        #expect(try Shuffle.order(of: reorderedInput, by: configuration, seed: seed) == order)
        #expect(try Shuffle.order(of: renumberedInput, by: configuration, seed: seed) == order)
        // Missing photos are the last ones.
        #expect(order.suffix(population.missing.count).sorted() == population.missing.sorted())

        if population.items.count > 100 {
            let other = try Shuffle.order(of: input, by: configuration, seed: ShuffleSeed(rawValue: 9))
            #expect(other != order, "\(configuration)")
        }
    }
}

@Test func photosWithoutAValueAreAGroupLikeAnyOther() throws {
    // 50 photos of 2024, 5 of 2025 and 5 without a date.
    let items = (Int64(1)...60).map { id in
        let year: ShuffleGroupKey =
            switch id {
            case ...50: .captureYear(1_704_067_200_000)
            case ...55: .captureYear(1_735_689_600_000)
            default: .captureYear(nil)
            }
        return ShuffleItem(id: id, group: year)
    }
    let input = try ShuffleInput(items, groupedBy: .captureYear)
    let seed = ShuffleSeed(rawValue: 1)
    let order = try Shuffle.order(of: input, by: .stratified(by: .captureYear), seed: seed)
    #expect(order.sorted() == Array(1...60))
    // Each of the first 5 rounds has one of them.
    for round in 0..<5 {
        #expect(order[round * 3..<round * 3 + 3].count { $0 > 55 } == 1)
    }
}

@Test func noPhotoOrGroupIsFavored() throws {
    // With groups of the same size, every photo is equally likely to be first or
    // last, whatever its ID and the key of its group.
    var population = Population("three groups of four")
    population.addFolder(1, in: nil, photos: 0)
    for folder in Int64(2)...4 { population.addFolder(folder, in: 1, photos: 4) }
    for configuration in configurations {
        let input = try population.input(for: configuration)
        var first: [Int64: Int] = [:]
        var last: [Int64: Int] = [:]
        for seed in UInt64(0)..<2_400 {
            let order = try Shuffle.order(
                of: input, by: configuration, seed: ShuffleSeed(rawValue: seed))
            first[order[0], default: 0] += 1
            last[order[11], default: 0] += 1
        }
        for id in population.sortedIDs {
            // 200 expected, with a standard deviation of 14.
            #expect(abs(first[id, default: 0] - 200) < 75, "\(configuration), first: \(first)")
            #expect(abs(last[id, default: 0] - 200) < 75, "\(configuration), last: \(last)")
        }
    }
}

/// How many random numbers the others use depends on how many there are and on the strategy.
@Test func theOrderOfMissingPhotosDoesNotDependOnTheOthers() throws {
    let missing = Array(Int64(1_000)...1_030)
    var orders: Set<[Int64]> = []
    for count in [0, 1, 49, 50] as [Int64] {
        var population = Population("\(count) photos")
        population.addFolder(1, in: nil, photos: Int(count))
        population.missing = missing
        for configuration in configurations {
            let order = try Shuffle.order(
                of: population.input(for: configuration), by: configuration, seed: ShuffleSeed(rawValue: 6))
            orders.insert(order.suffix(missing.count))
        }
    }
    #expect(orders.count == 1)
    #expect(orders.first != missing)
}

@Test func theInputMustHaveTheGroupingOfTheConfiguration() throws {
    let items = [ShuffleItem(id: 1, group: .folder(1))]
    let tree = try ShuffleFolderTree([.init(folderID: 1, parentID: nil)])
    let byFolder = try ShuffleInput(items, groupedBy: .folder, in: tree)
    let byTopLevelFolder = try ShuffleInput(items, groupedBy: .topLevelFolder, in: tree)
    let ungrouped = try ShuffleInput(ungrouped: [1])
    let strength = try #require(ShuffleStrength(0.5))

    let mismatches: [(ShuffleInput, ShuffleConfiguration)] = [
        (byFolder, .uniform),
        (byFolder, .stratified(by: .captureYear)),
        (byFolder, .weighted(by: .topLevelFolder, strength: strength)),
        (byTopLevelFolder, .distributed(by: .folder)),
        // It would balance the top-level folders instead of every level.
        (byTopLevelFolder, .hierarchical()),
        (ungrouped, .stratified(by: .kind)),
        (ungrouped, .hierarchical()),
    ]
    for (input, configuration) in mismatches {
        let error = ShuffleError.groupingMismatch(
            input: input.grouping, configuration: configuration.grouping)
        #expect(throws: error, "\(configuration)") {
            try Shuffle.order(of: input, by: configuration, seed: ShuffleSeed(rawValue: 1))
        }
    }
}

@Test func aHierarchicalShuffleNeedsAFolderTree() throws {
    let input = try ShuffleInput([ShuffleItem(id: 1, group: .folder(1))], groupedBy: .folder)
    #expect(throws: ShuffleError.missingFolderTree) {
        try Shuffle.order(of: input, by: .hierarchical(), seed: ShuffleSeed(rawValue: 1))
    }
}

@Test func everyShuffleCanBeCanceledFromStartToEnd() throws {
    struct Stopped: Error {}
    final class Counter { var calls = 0 }
    var population = Population("large")
    population.addFolder(1, in: nil, photos: 0)
    for folder in Int64(2)...11 { population.addFolder(folder, in: 1, photos: 2_000) }
    let seed = ShuffleSeed(rawValue: 1)

    for configuration in configurations {
        let input = try population.input(for: configuration)
        let all = Counter()
        _ = try Shuffle.order(of: input, by: configuration, seed: seed) { all.calls += 1 }
        #expect(all.calls >= 20_000 / CancellationCheck.interval)
        for stop in [1, all.calls] {
            let counter = Counter()
            #expect(throws: Stopped.self, "\(configuration)") {
                try Shuffle.order(of: input, by: configuration, seed: seed) {
                    counter.calls += 1
                    if counter.calls == stop { throw Stopped() }
                }
            }
            #expect(counter.calls == stop)
        }
    }
}

// MARK: - Golden orders

/// The exact orders of algorithm version 1. A seed promises them, so if one
/// changes, `ShuffleConfiguration.algorithmVersion` must go up. They come from a
/// separate model of the decision, `scripts/shuffle-model.py`, not from this code.
///
/// Folder 1 is open and has photos 1–2 and the folders 2 (3–5) and 4 (13–14).
/// Folder 3 (6–12) is inside folder 2. Photos 20–24 are missing.
@Test func ordersOfVersionOneNeverChange() throws {
    #expect(ShuffleConfiguration.algorithmVersion == 1)
    let links: [ShuffleFolderTree.Link] = [
        .init(folderID: 1, parentID: nil), .init(folderID: 2, parentID: 1),
        .init(folderID: 3, parentID: 2), .init(folderID: 4, parentID: 1),
    ]
    let folders: [(Int64, ClosedRange<Int64>)] = [(1, 1...2), (2, 3...5), (3, 6...12), (4, 13...14)]
    let items = folders.flatMap { folder, ids in
        ids.map { ShuffleItem(id: $0, group: .folder(folder)) }
    }
    let grouped = try ShuffleInput(
        items, groupedBy: .folder, in: ShuffleFolderTree(links), missingItemIDs: Array(20...24))
    let ungrouped = try ShuffleInput(ungrouped: items.map(\.id), missingItemIDs: Array(20...24))
    let one = try #require(ShuffleRunLimit(1))
    func strength(_ value: Double) throws -> ShuffleStrength { try #require(ShuffleStrength(value)) }

    let golden: [(ShuffleConfiguration, [Int64])] = [
        (.uniform, [4, 1, 12, 11, 2, 3, 6, 10, 14, 8, 5, 9, 7, 13]),
        (.stratified(by: .folder), [14, 1, 7, 3, 6, 13, 5, 2, 4, 12, 11, 9, 10, 8]),
        (
            .weighted(by: .folder, strength: try strength(0)),
            [3, 14, 5, 7, 6, 1, 4, 12, 11, 9, 10, 8, 13, 2]
        ),
        (
            .weighted(by: .folder, strength: try strength(0.5)),
            [3, 14, 5, 4, 7, 1, 6, 12, 11, 9, 10, 8, 13, 2]
        ),
        (
            .weighted(by: .folder, strength: try strength(1)),
            [3, 14, 5, 4, 7, 1, 2, 6, 13, 12, 11, 9, 10, 8]
        ),
        (.distributed(by: .folder), [7, 3, 1, 6, 12, 14, 5, 11, 13, 9, 10, 4, 8, 2]),
        (.hierarchical(), [1, 14, 7, 3, 13, 2, 5, 6, 12, 4, 11, 9, 10, 8]),
        (
            .weighted(by: .folder, strength: try strength(0), runLimit: one),
            [3, 7, 14, 6, 5, 12, 1, 11, 4, 9, 13, 10, 2, 8]
        ),
        (.distributed(by: .folder, runLimit: one), [7, 3, 1, 6, 14, 12, 5, 11, 13, 9, 4, 10, 2, 8]),
        (.hierarchical(runLimit: one), [1, 7, 14, 6, 3, 12, 13, 11, 2, 9, 5, 10, 4, 8]),
    ]
    for (configuration, expected) in golden {
        let order = try Shuffle.order(
            of: configuration == .uniform ? ungrouped : grouped, by: configuration,
            seed: ShuffleSeed(rawValue: 2_026))
        #expect(order == expected + [21, 22, 20, 24, 23], "\(configuration)")
    }
}
