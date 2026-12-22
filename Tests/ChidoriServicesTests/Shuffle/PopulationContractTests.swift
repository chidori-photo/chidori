// Covers how photos are found for a shuffle, and seeds, in
// features/browsing/shuffle.feature.
import Foundation
import Testing
@testable import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & ShuffleCatalog
    & FolderTestSeeding & DamagedTreeSeeding

/// 2024-12-31 23:59 and 2025-01-01 00:01, and noon one and 40 days later, as local
/// clock times in milliseconds.
private let beforeMidnight: Int64 = 1_735_689_540_000
private let afterMidnight: Int64 = 1_735_689_660_000
private let nextDay: Int64 = 1_735_819_200_000
private let nextMonth: Int64 = 1_739_188_800_000

/// A library with folders at several levels. Items are named by letters, so that
/// a test can say which of them it expects.
private struct Library {
    let catalog: any Catalog
    let root: Int64
    let trip: Int64
    let day: Int64
    let empty: Int64
    let similar: Int64
    let gone: Int64
    let ids: [String: Int64]

    init(_ kind: CatalogKind) throws {
        let catalog: any Catalog = switch kind {
        case .fake: FakeCatalog()
        case .grdb: try CatalogDatabase(path: ":memory:")
        }
        self.catalog = catalog
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        )).id
        trip = try catalog.seedFolder(parentID: root, path: "Library/Trip", indexState: .indexed).id
        // Its ID is higher than that of a folder below Trip, so the order of the
        // IDs doesn't follow the tree.
        similar = try catalog.seedFolder(parentID: root, path: "Library/Trip 2", indexState: .indexed).id
        day = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Day", indexState: .indexed).id
        empty = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Empty", indexState: .indexed).id
        gone = try catalog.seedFolder(parentID: trip, path: "Library/Trip/Gone", indexState: .indexed).id
        _ = try catalog.markFolderMissing(folderID: gone)

        try catalog.upsertMediaItems([
            Self.draft("r", root, "Library", date: beforeMidnight),
            Self.draft("a", trip, "Library/Trip", date: beforeMidnight),
            Self.draft("b", trip, "Library/Trip", date: afterMidnight, .video),
            Self.draft("c", trip, "Library/Trip", .unsupported),
            Self.draft("d", day, "Library/Trip/Day", date: nextDay),
            Self.draft("e", day, "Library/Trip/Day", date: nextMonth),
            Self.draft("f", day, "Library/Trip/Day"),
            // Only its folder is missing: a listing hasn't shown it yet.
            Self.draft("g", gone, "Library/Trip/Gone", date: nextDay),
            Self.draft("s", similar, "Library/Trip 2", date: nextDay),
        ])
        var ids: [String: Int64] = [:]
        for folderID in [root, trip, day, gone, similar] {
            for item in try catalog.mediaItems(inFolder: folderID) {
                ids[item.displayName] = item.id
            }
        }
        self.ids = ids
        _ = try catalog.setMediaItemColorLabels(ids: [try #require(ids["a"]), try #require(ids["e"])], label: .red)
        _ = try catalog.setMediaItemColorLabels(ids: [try #require(ids["b"])], label: .purple)
        try catalog.markMediaItemsMissing(ids: [try #require(ids["f"])])
    }

    private static func draft(
        _ name: String, _ folderID: Int64, _ folder: String, date: Int64? = nil,
        _ kind: MediaKind = .photo
    ) throws -> MediaItemDraft {
        let metadata: TechnicalMetadata = switch kind {
        case .photo: .photo(try PhotoMetadata(captureDate: date))
        case .video: .video(try VideoMetadata(captureDate: date))
        case .unsupported: .unsupported
        }
        return try MediaItemDraft(
            volumeID: 1, folderID: folderID, kind: kind, path: try RelativePath("\(folder)/\(name)"),
            randomKey: try #require(RandomKey(1)), metadata: metadata, fileSize: 1, modifiedAt: 1,
            dateAdded: 1)
    }

    func read(
        _ population: Population, _ configuration: ShuffleConfiguration
    ) throws -> PopulationInput {
        try catalog.shuffleInput(of: population, for: configuration, checkCancellation: {})
    }

    /// The names of these items in alphabetical order.
    func names(_ itemIDs: some Sequence<Int64>) -> String {
        let itemIDs = Set(itemIDs)
        return ids.filter { itemIDs.contains($0.value) }.keys.sorted().joined()
    }

    /// The groups in the order of their keys, such as `["ab", "c"]`.
    func groups(_ input: ShuffleInput) -> [String] {
        zip(input.groupStarts, input.groupStarts.dropFirst()).map { names(input.itemIDs[$0..<$1]) }
    }
}

@Test(arguments: CatalogKind.allCases)
func aPopulationHasTheItemsOfAFolderOrOfEverythingBelowIt(kind: CatalogKind) throws {
    let library = try Library(kind)
    for (folderID, own, ownMissing, all, allMissing) in [
        (library.root, "r", "", "abcders", "fg"),
        (library.trip, "abc", "", "abcde", "fg"),
        (library.day, "de", "f", "de", "f"),
        (library.gone, "", "g", "", "g"),
        (library.empty, "", "", "", ""),
    ] {
        for (includesSubfolders, present, missing) in [(false, own, ownMissing), (true, all, allMissing)] {
            let population = Population(folderID: folderID, includesSubfolders: includesSubfolders)
            for configuration in [
                ShuffleConfiguration.uniform, .stratified(by: .captureDay), .hierarchical(),
            ] {
                let read = try library.read(population, configuration)
                #expect(library.names(read.input.itemIDs) == present, "\(population) \(configuration)")
                #expect(read.input.itemIDs.count == present.count)
                #expect(library.names(read.input.missingItemIDs) == missing, "\(population)")
                #expect(read.input.missingItemIDs.count == missing.count)
                #expect(read.lastItemID == library.ids.values.max())
            }
            let ids = try library.catalog.itemIDs(of: population, newerThan: nil, checkCancellation: {})
            #expect(library.names(ids.itemIDs) == String((present + missing).sorted()))
            #expect(ids.itemIDs.count == present.count + missing.count)
            #expect(ids.lastItemID == library.ids.values.max())
        }
    }
}

@Test(arguments: CatalogKind.allCases)
func aPopulationIsReadWithTheGroupsOfEveryCriterion(kind: CatalogKind) throws {
    let library = try Library(kind)
    let whole = Population(folderID: library.root, includesSubfolders: true)
    // Folders are in the order of their IDs, dates from old to new, and items
    // without a date or label come first.
    let expected: [ShuffleGrouping: [String]] = [
        .folder: ["r", "abc", "s", "de"],
        .topLevelFolder: ["r", "abcde", "s"],
        .captureYear: ["c", "ar", "bdes"],
        .captureMonth: ["c", "ar", "bds", "e"],
        .captureDay: ["c", "ar", "b", "ds", "e"],
        .colorLabel: ["cdrs", "ae", "b"],
        .kind: ["ders" + "a", "b", "c"].map { String($0.sorted()) },
    ]
    for grouping in ShuffleGrouping.allCases {
        let read = try library.read(whole, .stratified(by: grouping))
        #expect(library.groups(read.input) == expected[grouping], "\(grouping)")
        #expect(read.input.grouping == grouping)
    }
    #expect(try library.read(whole, .uniform).input.grouping == nil)

    // Below another folder, other folders are at the top level.
    let trip = Population(folderID: library.trip, includesSubfolders: true)
    let branches = try library.read(trip, .stratified(by: .topLevelFolder))
    #expect(library.groups(branches.input) == ["abc", "de"])
}

@Test(arguments: CatalogKind.allCases)
func aHierarchicalShuffleGetsTheFoldersFromTheOpenOneDown(kind: CatalogKind) throws {
    let library = try Library(kind)
    let trip = Population(folderID: library.trip, includesSubfolders: true)

    let hierarchy = try #require(try library.read(trip, .hierarchical()).input.hierarchy)

    #expect(hierarchy.tree.folderIDs == [library.trip, library.day, library.empty, library.gone])
    #expect(hierarchy.tree.topLevelFolder(of: library.trip) == library.trip)
    #expect(hierarchy.tree.topLevelFolder(of: library.day) == library.day)
    #expect(hierarchy.folderOfGroup.map { hierarchy.tree.folderIDs[$0] } == [library.trip, library.day])

    let own = try library.read(Population(folderID: library.trip), .hierarchical())
    #expect(own.input.hierarchy?.tree.folderIDs == [library.trip])
}

@Test(arguments: CatalogKind.allCases)
func foldersThatContainEachOtherAreRefusedOrReadOnce(kind: CatalogKind) throws {
    let library = try Library(kind)
    try library.catalog.putFolder(library.trip, inside: library.day)
    let trip = Population(folderID: library.trip, includesSubfolders: true)

    for configuration in [ShuffleConfiguration.hierarchical(), .stratified(by: .topLevelFolder)] {
        #expect(throws: ShuffleError.folderCycle(library.trip)) {
            _ = try library.read(trip, configuration)
        }
    }
    // Without the tree, a shuffle still ends and has every item once.
    let read = try library.read(trip, .stratified(by: .folder))
    #expect(library.groups(read.input) == ["abc", "de"])
    // The folders above no longer lead there.
    let whole = Population(folderID: library.root, includesSubfolders: true)
    #expect(library.names(try library.read(whole, .hierarchical()).input.itemIDs) == "rs")
}

@Test(arguments: CatalogKind.allCases)
func onlyNewerItemsOfThePopulationAreRead(kind: CatalogKind) throws {
    let library = try Library(kind)
    let whole = Population(folderID: library.root, includesSubfolders: true)
    let trip = Population(folderID: library.trip, includesSubfolders: true)
    let d = try #require(library.ids["d"])
    let last = try #require(library.ids.values.max())
    func newer(_ population: Population, than id: Int64) throws -> PopulationItemIDs {
        try library.catalog.itemIDs(of: population, newerThan: id, checkCancellation: {})
    }

    #expect(library.names(try newer(whole, than: d).itemIDs) == "efgs")
    #expect(library.names(try newer(trip, than: d).itemIDs) == "efg")
    #expect(try newer(Population(folderID: library.trip), than: d).itemIDs == [])
    #expect(try newer(trip, than: last) == PopulationItemIDs(itemIDs: [], lastItemID: last))
}

@Test(arguments: CatalogKind.allCases)
func anUnknownFolderHasNoPopulationOrSeed(kind: CatalogKind) throws {
    let catalog = try Library(kind).catalog
    let unknown = CatalogError.folderNotFound(999)
    for includesSubfolders in [false, true] {
        let population = Population(folderID: 999, includesSubfolders: includesSubfolders)
        #expect(throws: unknown) {
            _ = try catalog.shuffleInput(of: population, for: .uniform, checkCancellation: {})
        }
        for id in [nil, 1] as [Int64?] {
            #expect(throws: unknown) {
                _ = try catalog.itemIDs(of: population, newerThan: id, checkCancellation: {})
            }
        }
    }
    #expect(throws: unknown) { _ = try catalog.shuffleSeed(ofFolder: 999) }
    #expect(throws: unknown) {
        try catalog.setShuffleSeed(ShuffleSeed(rawValue: 1), ofFolder: 999)
    }
}

@Test(arguments: CatalogKind.allCases)
func aSeedBelongsToOneFolder(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    #expect(try catalog.shuffleSeed(ofFolder: library.trip) == nil)

    // The highest number doesn't fit in a signed one.
    for number in [UInt64.max, 0, 7] {
        try catalog.setShuffleSeed(ShuffleSeed(rawValue: number), ofFolder: library.trip)
        #expect(try catalog.shuffleSeed(ofFolder: library.trip)?.rawValue == number)
    }
    #expect(try catalog.shuffleSeed(ofFolder: library.day) == nil)
}

@Test(arguments: CatalogKind.allCases)
func readingAPopulationCanBeCanceled(kind: CatalogKind) throws {
    let library = try Library(kind)
    let whole = Population(folderID: library.root, includesSubfolders: true)
    let cancel: () throws -> Void = { throw CancellationError() }
    #expect(throws: CancellationError.self) {
        _ = try library.catalog.shuffleInput(of: whole, for: .uniform, checkCancellation: cancel)
    }
    for id in [nil, 1] as [Int64?] {
        #expect(throws: CancellationError.self) {
            _ = try library.catalog.itemIDs(of: whole, newerThan: id, checkCancellation: cancel)
        }
    }
}
